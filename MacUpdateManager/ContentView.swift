import AppKit
import SwiftUI
import UpdateKit

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var showInspector = true
    @State private var showIssues = false
    @State private var confirmUpdateAll = false
    @State private var warnAppManagement = false

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(selection: $model.section) {
                Section("Apps") {
                    sidebarRow(.updates, badge: model.counts.updates)
                    sidebarRow(.review, badge: model.counts.review)
                    sidebarRow(.all, badge: 0)
                    sidebarRow(.unsupported, badge: model.counts.unsupported)
                    sidebarRow(.ignored, badge: model.counts.ignored)
                    sidebarRow(.history, badge: 0)
                }
                Section("Homebrew") {
                    sidebarRow(.tools, badge: model.counts.outdatedTools)
                }
                if model.macPorts != nil {
                    Section("MacPorts") {
                        sidebarRow(.ports, badge: model.counts.outdatedPorts)
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210)
            .safeAreaInset(edge: .bottom) { statusFooter }
        } detail: {
            Group {
                if model.section == .tools {
                    ToolsTable()
                } else if model.section == .ports {
                    PortsTable()
                } else if model.section == .history {
                    HistoryView()
                } else {
                    AppsTable()
                }
            }
            .searchable(text: $model.searchText, placement: .toolbar, prompt: "Search")
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    AppUpdateBanner()
                    if model.appManagement == .denied { AppManagementBanner() }
                }
            }
        }
        .inspector(isPresented: $showInspector) {
            Group {
                if model.section == .history {
                    if let entry = model.selectedHistoryEntry {
                        HistoryDetailView(entry: entry)
                    } else {
                        ContentUnavailableView("No Selection", systemImage: "clock.arrow.circlepath",
                                               description: Text("Select an update to see how it was installed."))
                    }
                } else if model.section != .tools, model.section != .ports, let result = model.selectedResult {
                    AppDetailView(result: result)
                } else {
                    ContentUnavailableView("No Selection", systemImage: "app.dashed",
                                           description: Text("Select an app to see what each source reports."))
                }
            }
            .inspectorColumnWidth(min: 280, ideal: 320, max: 420)
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                let plans = model.installablePlans
                Button {
                    Task {
                        // Check App Management first so the batch doesn't
                        // stop at macOS's prompt halfway through.
                        if model.needsAppManagement(plans), model.appManagement != .granted,
                           await model.checkAppManagement() == .denied {
                            warnAppManagement = true
                        } else {
                            confirmUpdateAll = true
                        }
                    }
                } label: {
                    Label(plans.isEmpty ? "Update All" : "Update All (\(plans.count))", systemImage: "arrow.down.circle")
                }
                .help("Install every update Mac Update Manager can install itself")
                .disabled(plans.isEmpty || model.isChecking)
                .alert("Mac Update Manager Can't Replace Apps Yet", isPresented: $warnAppManagement) {
                    Button("Open App Management Settings") { model.openAppManagementSettings() }
                    Button("Update Anyway") { confirmUpdateAll = true }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Turn on Mac Update Manager in System Settings › Privacy & Security › App Management, then quit and reopen it. Without it, updates that replace an app will fail; Homebrew, App Store and installer-package updates still work.")
                }
                .confirmationDialog("Install \(plans.count) updates?", isPresented: $confirmUpdateAll) {
                    Button("Install \(plans.count) Updates") { model.install(plans) }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text(plans.map { "\($0.app.name) \($0.targetVersion)" }.joined(separator: ", ")
                        + "\n\nRunning apps are asked to quit first. Previous versions go to the Trash and can be restored from History.")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                if model.isChecking {
                    ProgressView().controlSize(.small)
                } else {
                    Button {
                        Task { await model.check() }
                    } label: {
                        Label("Check for Updates", systemImage: "arrow.clockwise")
                    }
                    .help("Check for updates (⌘R)")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                HelpButton()
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showInspector.toggle()
                } label: {
                    Label("Inspector", systemImage: "sidebar.trailing")
                }
            }
        }
        .navigationTitle(model.section.rawValue)
        .onAppear {
            model.openMainWindowAction = { openWindow(id: "main") }
            if AppDelegate.consumeLoginLaunch(), model.settings.showInMenuBar {
                // Started at login: stay in the menu bar.
                dismissWindow(id: "main")
                model.mainWindowClosed()
            } else {
                model.mainWindowOpened()
            }
        }
        .onDisappear { model.mainWindowClosed() }
        .sheet(isPresented: $model.showsAppUpdate) {
            AppUpdateSheet().environment(model)
        }
        .sheet(item: Binding(get: { model.uninstallRequest }, set: { if $0 == nil { model.cancelUninstall() } })) { request in
            UninstallSheet(plan: request.plan)
                .environment(model)
        }
        .alert("Installer Signed by Another Developer", isPresented: Binding(
            get: { model.signerQuestion != nil }, set: { if !$0 { model.answerSigner(.deny) } }),
            presenting: model.signerQuestion) { question in
            Button("Open Once") { model.answerSigner(.allowOnce) }
            Button("Always Trust for \(question.mismatch.app.name)") { model.answerSigner(.allowAlways) }
            Button("Don't Open", role: .cancel) { model.answerSigner(.deny) }
        } message: { question in
            Text(question.mismatch.warning)
        }
        .alert(Text(quitTitle), isPresented: Binding(
            get: { model.quitQuestion != nil }, set: { if !$0 { model.answerQuit(.cancel) } }),
            presenting: model.quitQuestion) { question in
            if question.request.isForce {
                Button("Force Quit", role: .destructive) { model.answerQuit(.quit) }
                Button("Always Force Quit Without Asking") { model.answerQuit(.quit, always: true) }
            } else {
                Button(question.request.reason == .update ? "Quit and Update" : "Quit and Remove") { model.answerQuit(.quit) }
                Button("Always Quit Without Asking") { model.answerQuit(.quit, always: true) }
            }
            Button("Cancel", role: .cancel) { model.answerQuit(.cancel) }
        } message: { question in
            if question.request.isForce {
                Text("\(question.request.summary)\n\n\(question.request.details)")
            } else {
                Text("\(question.request.summary)\n\n\(question.request.details)\n\nEach is asked to quit, as if you chose Quit, so an app with unsaved work can ask you to save it. \(question.request.reason == .update ? "The app opens again after the update." : "")")
            }
        }
        .alert("Mac Update Manager", isPresented: Binding(
            get: { model.alertMessage != nil }, set: { if !$0 { model.alertMessage = nil } })) {
            Button("OK") {}
        } message: {
            Text(model.alertMessage ?? "")
        }
    }

    private var quitTitle: String {
        model.quitQuestion?.request.title ?? "Quit?"
    }

    private func sidebarRow(_ section: AppModel.Section, badge: Int) -> some View {
        Label(section.rawValue, systemImage: section.symbol)
            .badge(badge)
            .tag(section)
    }

    private var statusFooter: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let error = model.preferencesError {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            if model.isInstalling {
                Text("Installing updates…")
            }
            if model.isChecking {
                Text("Checking…")
            } else if let date = model.lastChecked {
                Text("Checked \(date, format: .relative(presentation: .named))")
            }
            if !model.issues.isEmpty {
                Button {
                    showIssues = true
                } label: {
                    Label("\(model.issues.count) source problems", systemImage: "exclamationmark.triangle")
                }
                .buttonStyle(.link)
                .popover(isPresented: $showIssues, arrowEdge: .trailing) { IssuesView(issues: model.issues) }
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
    }
}

struct AppsTable: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let rows = model.visibleResults
        Table(rows, selection: $model.selection, sortOrder: $model.sortOrder) {
            TableColumn("App", value: \.app.name) { result in
                HStack(spacing: 8) {
                    AppIcon(path: result.app.path)
                    Text(result.app.name).lineLimit(1)
                }
            }
            .width(min: 180, ideal: 260)
            TableColumn("Installed", value: \.installedText) { Text($0.installedText).monospacedDigit() }
                .width(min: 80, ideal: 120)
            TableColumn("Available", value: \.availableText) { result in
                Text(result.availableText)
                    .monospacedDigit()
                    .fontWeight(result.status == .updateAvailable ? .semibold : .regular)
            }
            .width(min: 80, ideal: 120)
            TableColumn("Source", value: \.sourceText)
                .width(min: 100, ideal: 130)
            TableColumn("Confidence", value: \.confidenceRank) { result in
                if result.best != nil { ConfidenceView(confidence: result.confidence) }
            }
            .width(min: 70, ideal: 90)
            TableColumn("Status", value: \.statusRank) { result in
                if let state = model.installStates[result.id] {
                    InstallStateLabel(state: state, transfer: model.installs.transfers[result.id])
                } else {
                    StatusLabel(status: result.status)
                }
            }
                .width(min: 150, ideal: 170)
        }
        .contextMenu(forSelectionType: AppCheckResult.ID.self) { ids in
            if let id = ids.first {
                if let result = model.visibleResults.first(where: { $0.id == id }),
                   let plan = model.plan(for: result), plan.method.isAutomatic,
                   model.installStates[id]?.isPending != true {
                    Button("Update to \(plan.targetVersion)") { model.install([plan]) }
                    Divider()
                }
                if let result = model.visibleResults.first(where: { $0.id == id }) {
                    Button("Open \(result.app.name)") { model.launch(result.app) }
                    Divider()
                    if result.status.isActionable, let version = result.availableVersion {
                        Button("Skip \(version)") { model.skip(version, of: result.app, until: nil) }
                    }
                    if !result.app.isAppleSystemApp {
                        Button("Uninstall \(result.app.name)\u{2026}") { model.prepareUninstall(result) }
                    }
                    if model.preference(for: result.app).isIgnored() {
                        Button("Stop Ignoring") { model.stopIgnoring(result.app) }
                    } else {
                        Menu("Ignore \(result.app.name)") {
                            ForEach(IgnorePeriod.allCases) { period in
                                Button(period.title) { model.ignore(result.app, until: period.until) }
                            }
                        }
                    }
                    Divider()
                }
                Button("Reveal in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: id)])
                }
            }
        }
        .overlay {
            if rows.isEmpty {
                emptyState
            }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if model.isChecking && model.run == nil {
            ProgressView("Checking your apps…")
        } else if !model.searchText.isEmpty {
            ContentUnavailableView.search(text: model.searchText)
        } else if model.section == .updates {
            ContentUnavailableView("Everything Is Up to Date", systemImage: "checkmark.circle",
                                   description: Text("No source lists a newer version of your apps."))
        } else if model.section == .review {
            ContentUnavailableView("Nothing to Review", systemImage: "checkmark.seal",
                                   description: Text("Every app was matched by its bundle ID, its own feed, or your confirmation."))
        } else {
            ContentUnavailableView("Nothing Here", systemImage: "tray")
        }
    }
}

struct ToolsTable: View {
    @Environment(AppModel.self) private var model
    @State private var confirmUpgradeAll = false
    @State private var selection = Set<CLIToolResult.ID>()
    @State private var pendingUninstall: CLIToolResult?

    var body: some View {
        let tools = model.visibleTools
        let upgradable = model.upgradableTools
        Table(tools, selection: $selection) {
            TableColumn("Formula") { tool in
                VStack(alignment: .leading, spacing: 1) {
                    Text(tool.name)
                    if let summary = tool.summary {
                        Text(summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            .width(min: 200, ideal: 360)
            TableColumn("Installed") { Text($0.installedVersion).monospacedDigit() }
                .width(min: 80, ideal: 120)
            TableColumn("Latest") { tool in
                Text(tool.latestVersion)
                    .monospacedDigit()
                    .fontWeight(tool.isOutdated ? .semibold : .regular)
            }
            .width(min: 80, ideal: 120)
            TableColumn("Status") { tool in
                if let state = model.toolStates[tool.name] {
                    InstallStateLabel(state: state)
                } else if tool.isPinned {
                    Label("Pinned", systemImage: "pin.fill").foregroundStyle(.secondary)
                } else if tool.isOutdated {
                    StatusLabel(status: .updateAvailable)
                } else {
                    StatusLabel(status: .upToDate)
                }
            }
            TableColumn("") { tool in
                if tool.isOutdated, !tool.isPinned, model.toolStates[tool.name]?.isPending != true {
                    Button("Upgrade") { model.upgradeTools([tool]) }
                        .controlSize(.small)
                }
            }
            .width(min: 80, ideal: 90)
        }
        .contextMenu(forSelectionType: CLIToolResult.ID.self) { ids in
            let picked = model.visibleTools.filter { ids.contains($0.id) && $0.isOutdated && !$0.isPinned }
            if !picked.isEmpty {
                Button(picked.count == 1 ? "Upgrade \(picked[0].name)" : "Upgrade \(picked.count) Formulae") {
                    model.upgradeTools(picked)
                }
            }
            if let tool = model.visibleTools.first(where: { ids.contains($0.id) }) {
                if let page = tool.homepage {
                    Button("Open Homepage") { NSWorkspace.shared.open(page) }
                }
                Divider()
                Button("Uninstall \(tool.name)\u{2026}") { pendingUninstall = tool }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if !upgradable.isEmpty || model.isUpgradingTools {
                HStack {
                    Text(model.isUpgradingTools ? "Upgrading with Homebrew…" : "\(upgradable.count) formulae can be upgraded")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Upgrade All (\(upgradable.count))") { confirmUpgradeAll = true }
                        .disabled(upgradable.isEmpty)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.bar)
            }
        }
        .confirmationDialog("Uninstall \(pendingUninstall?.name ?? "")?",
                            isPresented: Binding(get: { pendingUninstall != nil }, set: { if !$0 { pendingUninstall = nil } }),
                            presenting: pendingUninstall) { tool in
            Button("Uninstall", role: .destructive) { model.uninstallTool(tool) }
            Button("Cancel", role: .cancel) {}
        } message: { tool in
            Text("Runs brew uninstall --formula \(tool.name). Homebrew won't remove it if other installed formulae need it.")
        }
        .confirmationDialog("Upgrade \(upgradable.count) formulae with Homebrew?", isPresented: $confirmUpgradeAll) {
            Button("Upgrade \(upgradable.count)") { model.upgradeTools(upgradable) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(upgradable.map(\.name).joined(separator: ", ") + "\n\nPinned formulae are left alone.")
        }
        .overlay {
            if tools.isEmpty {
                if let error = model.toolsError {
                    ContentUnavailableView("Homebrew Unavailable", systemImage: "terminal", description: Text(error))
                } else if model.isChecking {
                    ProgressView()
                } else {
                    ContentUnavailableView("No Formulae Installed", systemImage: "terminal")
                }
            }
        }
    }
}

struct IssuesView: View {
    let issues: [SourceIssue]

    var body: some View {
        List(issues, id: \.self) { issue in
            VStack(alignment: .leading, spacing: 2) {
                Text(issue.source.displayName).font(.headline)
                if let id = issue.appID {
                    Text((id as NSString).lastPathComponent).font(.caption).foregroundStyle(.secondary)
                }
                Text(issue.message).font(.callout)
            }
            .padding(.vertical, 2)
        }
        .frame(width: 380, height: 300)
    }
}

/// Shown above the list while App Management is off.
struct AppManagementBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.shield").foregroundStyle(.orange).font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text("App Management is off").font(.headline)
                Text("Mac Update Manager can't replace apps until you turn it on in Privacy & Security, then reopen it.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Open Settings") { model.openAppManagementSettings() }
            Button("Check Again") { Task { await model.checkAppManagement() } }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.orange.opacity(0.12))
    }
}

struct HelpButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button { openWindow(id: "help") } label: { Label("Help", systemImage: "questionmark.circle") }
            .help("Mac Update Manager Help (⌘?)")
    }
}
