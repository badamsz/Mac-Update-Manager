import AppKit
import SwiftUI
import UpdateKit

/// How an update will be installed, with the button that does it.
struct InstallSection: View {
    @Environment(AppModel.self) private var model
    let plan: UpdatePlan

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Install").font(.headline)
            Label(plan.method.summary, systemImage: plan.method.isAutomatic ? "shippingbox" : "hand.raised")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            if let token = plan.adoptCask {
                Label("Then managed by Homebrew as \(token)", systemImage: "mug")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if let state = model.installStates[plan.id] {
                InstallStateLabel(state: state, transfer: model.installs.transfers[plan.id], showsDetail: true)
            }
            HStack {
                if plan.method.isAutomatic {
                    Button("Update to \(plan.targetVersion)") { model.install([plan]) }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.installStates[plan.id]?.isPending == true)
                } else if case let .manual(page?, _) = plan.method {
                    Button("Open Download Page") { NSWorkspace.shared.open(page) }
                }
            }
        }
    }
}

struct InstallStateLabel: View {
    let state: AppModel.InstallState
    /// Download progress, when the job is downloading and it's known.
    var transfer: TransferProgress?
    var showsDetail = false

    var body: some View {
        switch state {
        case .queued:
            Label("Queued", systemImage: "clock").foregroundStyle(.secondary)
        case let .running(stage):
            if stage == .downloading, let transfer {
                HStack(spacing: 6) {
                    if let fraction = transfer.fraction {
                        ProgressView(value: fraction).frame(width: showsDetail ? 160 : 60)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                    Text(showsDetail ? "Downloading \(transfer.summary)" : transfer.fraction.map { "\(Int($0 * 100))%" } ?? transfer.text)
                        .monospacedDigit()
                }
                .help("Downloading \(transfer.summary)")
            } else {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(stage.rawValue)
                }
            }
        case let .done(message):
            Label(showsDetail ? message : "Updated", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .help(message)
                .fixedSize(horizontal: false, vertical: showsDetail)
        case let .handedOff(message):
            Label(showsDetail ? message : (message.contains("App Store") ? "Finish in App Store" : "Finish in Installer"),
                  systemImage: "arrow.up.forward.app")
                .foregroundStyle(.orange)
                .help(message)
                .fixedSize(horizontal: false, vertical: showsDetail)
        case let .failed(message):
            Label(showsDetail ? message : "Failed", systemImage: "xmark.octagon.fill")
                .foregroundStyle(.red)
                .help(message)
                .fixedSize(horizontal: false, vertical: showsDetail)
        }
    }
}

/// Past updates, newest first, with Restore for those whose previous
/// version is still in the Trash.
struct HistoryView: View {
    @Environment(AppModel.self) private var model
    @State private var pendingRestore: HistoryEntry?

    var body: some View {
        @Bindable var model = model
        let entries = model.history.entries
        Table(entries, selection: $model.historySelection) {
            TableColumn("Date") { Text($0.date, format: .dateTime.month().day().hour().minute()) }
                .width(min: 110, ideal: 130)
            TableColumn("App") { entry in
                HStack(spacing: 8) {
                    AppIcon(path: entry.appPath, bundleIdentifier: entry.bundleIdentifier)
                    Text(entry.appName).lineLimit(1)
                }
            }
            .width(min: 160, ideal: 220)
            TableColumn("From") { Text($0.fromVersion).monospacedDigit() }.width(min: 70, ideal: 100)
            TableColumn("To") { Text($0.toVersion).monospacedDigit() }.width(min: 70, ideal: 100)
            TableColumn("How") { entry in
                Text(([entry.method] + entry.notes).joined(separator: " · "))
                    .lineLimit(1)
                    .help(([entry.method] + entry.notes).joined(separator: "\n"))
            }
            .width(min: 200, ideal: 380)
            TableColumn("") { entry in
                if entry.restored {
                    Text("Restored").foregroundStyle(.secondary)
                } else if entry.canRestore {
                    Button("Restore \(entry.fromVersion)") { pendingRestore = entry }
                        .disabled(model.isInstalling)
                }
            }
            .width(min: 110, ideal: 140)
        }
        .onAppear { model.reloadHistory() }
        .overlay {
            if entries.isEmpty {
                ContentUnavailableView("No Updates Yet", systemImage: "clock.arrow.circlepath",
                                       description: Text("Updates installed by Mac Update Manager appear here."))
            }
        }
        .confirmationDialog("Restore \(pendingRestore?.appName ?? "") \(pendingRestore?.fromVersion ?? "")?",
                            isPresented: Binding(get: { pendingRestore != nil }, set: { if !$0 { pendingRestore = nil } }),
                            presenting: pendingRestore) { entry in
            Button("Restore") { Task { await model.restore(entry) } }
            Button("Cancel", role: .cancel) {}
        } message: { entry in
            Text("Version \(entry.toVersion) goes to the Trash and \(entry.fromVersion) is put back. Quit \(entry.appName) first.")
        }
    }
}

/// One past update in full, for the inspector.
struct HistoryDetailView: View {
    @Environment(AppModel.self) private var model
    let entry: HistoryEntry
    @State private var confirmRestore = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    AppIcon(path: entry.appPath, bundleIdentifier: entry.bundleIdentifier, size: 48)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.appName).font(.title3.weight(.semibold))
                        Text("\(entry.fromVersion) → \(entry.toVersion)").foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                LabeledContent("Date") { Text(entry.date, format: .dateTime) }
                VStack(alignment: .leading, spacing: 4) {
                    Text("How").font(.headline)
                    Text(entry.method).textSelection(.enabled)
                    ForEach(entry.notes, id: \.self) { Text($0).foregroundStyle(.secondary) }
                }
                .font(.callout)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Location").font(.headline)
                    Text(entry.kind == .formulaUpgrade ? "Homebrew formula \(entry.appName)" : entry.kind == .portUpgrade ? "MacPorts port \(entry.appName)" : entry.appPath)
                        .textSelection(.enabled)
                    if let previous = entry.previousPath {
                        Text("Previously \(previous)").foregroundStyle(.secondary)
                    }
                    if let cask = entry.adoptedCask {
                        Text("Adopted into Homebrew as \(cask)").foregroundStyle(.secondary)
                    }
                }
                .font(.callout)
                if entry.restored {
                    Label("Restored to \(entry.fromVersion)", systemImage: "arrow.uturn.backward.circle")
                        .foregroundStyle(.secondary)
                } else if entry.canRestore {
                    Button("Restore \(entry.fromVersion)") { confirmRestore = true }
                        .disabled(model.isInstalling)
                } else {
                    Text(entry.trashedPath == nil
                         ? "Can't be restored: this update went through Homebrew or the App Store."
                         : "Can't be restored: the previous version is no longer in the Trash.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .confirmationDialog("Restore \(entry.appName) \(entry.fromVersion)?", isPresented: $confirmRestore) {
            Button("Restore") { Task { await model.restore(entry) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Version \(entry.toVersion) goes to the Trash and \(entry.fromVersion) is put back. Quit \(entry.appName) first.")
        }
    }
}
