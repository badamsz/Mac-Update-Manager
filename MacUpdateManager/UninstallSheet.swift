import AppKit
import SwiftUI
import UpdateKit

/// Confirms an uninstall: what happens to the app, and which of its
/// settings and data to move to the Trash as well.
struct UninstallSheet: View {
    @Environment(AppModel.self) private var model
    let plan: UninstallPlan
    @State private var removeData = false
    @State private var excluded = Set<String>()
    /// What the installer package added: on by default, since its services
    /// would otherwise keep running code from an app that's gone.
    @State private var removePackage = true
    @State private var packageExcluded = Set<String>()

    private var chosen: [Leftover] {
        removeData ? plan.leftovers.filter { !excluded.contains($0.path) } : []
    }

    private var chosenPackageItems: [PackageItem] {
        guard removePackage, let package = plan.package else { return [] }
        return package.removableItems.filter { !packageExcluded.contains($0.path) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                AppIcon(path: plan.app.path, bundleIdentifier: plan.app.bundleIdentifier, size: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Uninstall \(plan.app.name)?").font(.title3.weight(.semibold))
                    Text(plan.app.path).font(.caption).foregroundStyle(.secondary)
                }
            }

            Label(plan.summary, systemImage: plan.cask == nil ? "trash" : "mug")
                .font(.callout)
            if plan.app.isAppStoreApp {
                Text("macOS may ask for your password, since App Store apps belong to the system.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let package = plan.package {
                PackageSection(package: package, removePackage: $removePackage, excluded: $packageExcluded) { uninstaller in
                    model.cancelUninstall()
                    NSWorkspace.shared.open(URL(fileURLWithPath: uninstaller))
                }
            }

            if plan.leftovers.isEmpty {
                Text("No settings or data found in your Library.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                Toggle("Also move its settings and data to the Trash (\(size(chosen.isEmpty ? plan.leftoverSize : chosen.reduce(0) { $0 + $1.size })))",
                       isOn: $removeData)
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(plan.leftovers) { item in
                            Toggle(isOn: Binding(
                                get: { !excluded.contains(item.path) },
                                set: { if $0 { excluded.remove(item.path) } else { excluded.insert(item.path) } }
                            )) {
                                HStack {
                                    Text(item.displayPath()).lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    Text(size(item.size)).foregroundStyle(.secondary).monospacedDigit()
                                }
                                .font(.callout)
                            }
                        }
                    }
                }
                .frame(maxHeight: 180)
                .disabled(!removeData)
                .opacity(removeData ? 1 : 0.5)
            }

            Text(plan.cask == nil
                 ? "Everything goes to the Trash. Restore in History puts the app back while it's still there."
                 : "Homebrew deletes the app itself, so History can't restore it; reinstall with brew install --cask \(plan.cask!). Settings and data still go to the Trash.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { model.cancelUninstall() }
                    .keyboardShortcut(.cancelAction)
                Button("Uninstall", role: .destructive) {
                    model.uninstall(plan, removing: chosen, packageItems: chosenPackageItems)
                }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520)
    }

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

/// "Installed by the package …": the vendor's uninstaller, if any, and what
/// the package added outside the app, grouped, with shared items and system
/// extensions shown but left alone.
private struct PackageSection: View {
    let package: PackageCleanup
    @Binding var removePackage: Bool
    @Binding var excluded: Set<String>
    let openUninstaller: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            let receipt = package.receipts.first
            Label(receipt.map { "Installed by the package \($0.id)\($0.version.map { " \($0)" } ?? "")." }
                  ?? "Background services run code from this app.", systemImage: "shippingbox")
                .font(.callout)

            ForEach(package.vendorUninstallers, id: \.self) { path in
                if let command = PackageCleanup.uninstallCommand(for: path) {
                    // A script: run it in Terminal rather than opening it in an editor.
                    VStack(alignment: .leading, spacing: 4) {
                        Text("The developer's own uninstaller may remove it more thoroughly. Run it in Terminal:")
                            .font(.caption).foregroundStyle(.secondary)
                        HStack {
                            Text(command).font(.caption.monospaced()).textSelection(.enabled)
                                .lineLimit(2).truncationMode(.middle)
                            Spacer()
                            Button("Copy") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(command, forType: .string)
                            }
                        }
                    }
                } else {
                    HStack {
                        Text("The developer's own uninstaller may remove it more thoroughly.")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Open \(((path as NSString).lastPathComponent as NSString).deletingPathExtension)") { openUninstaller(path) }
                    }
                }
            }

            if !package.removableItems.isEmpty {
                Toggle("Also remove what its installer added (\(package.removableItems.count) item\(package.removableItems.count == 1 ? "" : "s"); asks for your password)",
                       isOn: $removePackage)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(package.groups) { group in
                        Text(group.kind.title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        ForEach(group.items) { item in
                            if item.isRemovable {
                                Toggle(isOn: Binding(
                                    get: { !excluded.contains(item.path) },
                                    set: { if $0 { excluded.remove(item.path) } else { excluded.insert(item.path) } }
                                )) {
                                    Text(item.path).font(.callout).lineLimit(1).truncationMode(.middle)
                                        .help(item.label.map { "\(item.path)\nlaunchd job \($0), stopped first" } ?? item.path)
                                }
                                .disabled(!removePackage)
                            } else {
                                VStack(alignment: .leading, spacing: 1) {
                                    Label(item.path, systemImage: "lock").font(.callout).lineLimit(1).truncationMode(.middle)
                                    if let reason = item.keptReason {
                                        Text(reason).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 160)
            .opacity(removePackage || package.removableItems.isEmpty ? 1 : 0.5)
        }
    }
}
