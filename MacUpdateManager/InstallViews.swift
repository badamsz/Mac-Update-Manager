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
                InstallStateLabel(state: state, showsDetail: true)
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
    var showsDetail = false

    var body: some View {
        switch state {
        case .queued:
            Label("Queued", systemImage: "clock").foregroundStyle(.secondary)
        case let .running(stage):
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(stage.rawValue)
            }
        case let .done(message):
            Label(showsDetail ? message : "Updated", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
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
        let entries = model.history.entries
        Table(entries) {
            TableColumn("Date") { Text($0.date, format: .dateTime.month().day().hour().minute()) }
                .width(min: 110, ideal: 130)
            TableColumn("App") { entry in
                HStack(spacing: 8) {
                    AppIcon(path: entry.appPath)
                    Text(entry.appName).lineLimit(1)
                }
            }
            .width(min: 160, ideal: 220)
            TableColumn("From") { Text($0.fromVersion).monospacedDigit() }.width(min: 70, ideal: 100)
            TableColumn("To") { Text($0.toVersion).monospacedDigit() }.width(min: 70, ideal: 100)
            TableColumn("How") { entry in
                Text(([entry.method] + entry.notes).joined(separator: " · "))
                    .lineLimit(2)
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
