import SwiftUI
import UpdateKit

/// Confirms an uninstall: what happens to the app, and which of its
/// settings and data to move to the Trash as well.
struct UninstallSheet: View {
    @Environment(AppModel.self) private var model
    let plan: UninstallPlan
    @State private var removeData = false
    @State private var excluded = Set<String>()

    private var chosen: [Leftover] {
        removeData ? plan.leftovers.filter { !excluded.contains($0.path) } : []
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
            if let pkg = plan.packageID {
                Label("Installed by the package \(pkg). Helpers it added (background services, extensions) may remain; use the vendor's uninstaller if it has one.",
                      systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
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
                Button("Uninstall", role: .destructive) { model.uninstall(plan, removing: chosen) }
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
