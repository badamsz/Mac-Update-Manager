import AppKit
import ServiceManagement
import SwiftUI
import UpdateKit

/// Mac Update Manager › Settings (⌘,).
struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            NotificationSettings().tabItem { Label("Notifications", systemImage: "bell") }
            AutomaticSettings().tabItem { Label("Automatic Updates", systemImage: "arrow.triangle.2.circlepath") }
            GitHubSettings().tabItem { Label("GitHub", systemImage: "key") }
        }
        .frame(width: 520)
        .padding(.vertical, 8)
    }
}

private struct GeneralSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section {
                Toggle("Open at login", isOn: $settings.launchAtLogin)
                    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                        settings.refreshLoginItem()
                    }
                if settings.launchAtLoginNeedsApproval || settings.launchAtLoginError != nil {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(settings.launchAtLoginError ?? "Allow Mac Update Manager in System Settings › General › Login Items & Extensions.")
                            .font(.caption)
                            .foregroundStyle(settings.launchAtLoginError == nil ? .orange : .red)
                            .fixedSize(horizontal: false, vertical: true)
                        if settings.launchAtLoginNeedsApproval || settings.launchAtLoginErrorIsSettings {
                            Button("Open Login Items Settings") { SMAppService.openSystemSettingsLoginItems() }
                                .controlSize(.small)
                        }
                    }
                }
                Toggle("Show in the menu bar", isOn: $settings.showInMenuBar)
                Toggle("Hide the Dock icon when the window is closed", isOn: $settings.hideDockIconWhenClosed)
                    .disabled(!settings.showInMenuBar)
            } footer: {
                Text("With the menu bar item shown, closing the window keeps Mac Update Manager checking in the background.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Picker("Check for updates", selection: $settings.checkIntervalHours) {
                    ForEach(AppSettings.intervalChoices, id: \.self) { hours in
                        Text(hours == 1 ? "Every hour" : hours == 24 ? "Once a day" : "Every \(hours) hours").tag(hours)
                    }
                }
                .onChange(of: settings.checkIntervalHours) { model.agent.reschedule() }
                LabeledContent("Last background check") {
                    if let date = settings.lastBackgroundCheck {
                        Text(date, format: .relative(presentation: .named))
                    } else {
                        Text("Not yet")
                    }
                }
            } footer: {
                Text("macOS may put a check off a little while on battery or when the Mac is busy.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Toggle("Quit apps and their background processes without asking", isOn: $settings.quitAppsWithoutAsking)
                Toggle("Force quit what doesn't quit when asked", isOn: $settings.forceQuitWithoutAsking)
                    .help("Without asking first: anything still running after the normal quit is stopped at once, along with the background service behind it. Unsaved work in it is lost.")
            } header: {
                Text("Installing and removing")
            } footer: {
                Text("An app is replaced or removed only once it and the helpers running from it (menu bar agents, updaters, XPC services) have quit. Mac Update Manager asks first unless this is on; either way each is asked to quit normally, so an app with unsaved work can ask you to save it. Automatic updates skip apps that are open unless this is on.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Version", value: model.currentAppVersion)
                Toggle("Check for new versions of Mac Update Manager", isOn: $settings.checkAppUpdates)
                Toggle("Include beta versions", isOn: $settings.appUpdateBetas)
                HStack {
                    Button("Check Now") { Task { await model.checkForAppUpdate(userInitiated: true) } }
                        .disabled(model.isCheckingAppUpdate)
                    if model.isCheckingAppUpdate { ProgressView().controlSize(.small) }
                    if !settings.skippedAppVersions.isEmpty {
                        Button("Stop Skipping \(settings.skippedAppVersions.sorted().joined(separator: ", "))") {
                            settings.skippedAppVersions = []
                        }
                    }
                }
                if let error = model.appUpdateError {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
            } header: {
                Text("Mac Update Manager updates")
            } footer: {
                Text("New versions come from the GitHub releases of badamsz/Mac-Update-Manager and are checked like any other update before the app relaunches.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct NotificationSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section {
                Toggle("Notify me about new updates", isOn: $settings.notificationsEnabled)
                    .onChange(of: settings.notificationsEnabled) { _, on in
                        if on { model.agent.requestNotificationPermission() }
                    }
                Text("One notification per check, for updates you haven't been told about. Nothing is announced while you're using the app.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Quiet hours") {
                Toggle("Don't notify during quiet hours", isOn: $settings.quietHoursEnabled)
                HStack {
                    DatePicker("From", selection: minuteBinding(\.startMinute), displayedComponents: .hourAndMinute)
                    DatePicker("to", selection: minuteBinding(\.endMinute), displayedComponents: .hourAndMinute)
                }
                .disabled(!settings.quietHoursEnabled)
            }
            Section {
                Text("To silence one app, select it and turn on **Mute notifications** under Settings for This App.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func minuteBinding(_ keyPath: WritableKeyPath<QuietHours, Int>) -> Binding<Date> {
        Binding {
            Calendar.current.startOfDay(for: Date()).addingTimeInterval(TimeInterval(model.settings.quietHours[keyPath: keyPath] * 60))
        } set: { date in
            let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
            model.settings.quietHours[keyPath: keyPath] = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        }
    }
}

private struct AutomaticSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section {
                Toggle("Upgrade Homebrew formulae automatically", isOn: $settings.autoUpgradeFormulae)
            } footer: {
                Text("After each background check, outdated formulae are upgraded with `brew upgrade`. Pinned formulae are left alone.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Apps that update automatically") {
                let apps = model.autoInstallApps
                if apps.isEmpty {
                    Text("None. Select an app and turn on **Install updates automatically** under Settings for This App.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    ForEach(apps) { app in
                        HStack {
                            AppIcon(path: app.path, bundleIdentifier: app.bundleIdentifier)
                            Text(app.name)
                            Spacer()
                            Button("Stop") { model.setAutoInstall(false, for: app) }
                                .buttonStyle(.link)
                        }
                    }
                }
                Text("Automatic installs use the same safety checks. Updates that need you — installer packages, App Store pages, apps updated by their vendor — are announced instead.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct GitHubSettings: View {
    @Environment(AppModel.self) private var model
    @State private var token = ""

    var body: some View {
        Form {
            Section {
                if model.github.hasToken {
                    LabeledContent("Token") { Text("Saved in your Keychain") }
                    HStack {
                        Button("Test") { Task { await model.github.test() } }
                        Button("Remove", role: .destructive) { model.github.remove() }
                    }
                } else {
                    SecureField("Personal access token", text: $token)
                    Button("Check and Save") {
                        Task {
                            await model.github.save(token)
                            if model.github.hasToken { token = "" }
                        }
                    }
                    .disabled(token.trimmingCharacters(in: .whitespaces).isEmpty || model.github.isVerifying)
                }
                if model.github.isVerifying {
                    ProgressView().controlSize(.small)
                } else if let message = model.github.message {
                    Text(message).font(.callout).foregroundStyle(.secondary)
                }
            } header: {
                Text("GitHub token (optional)")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Without a token, GitHub allows a limited number of lookups an hour, which a large check can run into. With one, GitHub releases are looked up through the API, and GitHub downloads are checked against the SHA-256 GitHub publishes for each file.")
                    Text("Create a fine-grained token with **Public repositories (read-only)** access and no other permissions. It's kept in your login Keychain; `mum` uses it too, or the MUM_GITHUB_TOKEN / GITHUB_TOKEN environment variable.")
                    Link("Create a token on GitHub…", destination: URL(string: "https://github.com/settings/personal-access-tokens/new")!)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
