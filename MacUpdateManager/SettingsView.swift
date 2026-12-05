import SwiftUI
import UpdateKit

/// Mac Update Manager › Settings (⌘,).
struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            NotificationSettings().tabItem { Label("Notifications", systemImage: "bell") }
            AutomaticSettings().tabItem { Label("Automatic Updates", systemImage: "arrow.triangle.2.circlepath") }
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
                if settings.launchAtLoginNeedsApproval {
                    Text("Approve Mac Update Manager in System Settings › General › Login Items.")
                        .font(.caption).foregroundStyle(.orange)
                }
                if let error = settings.launchAtLoginError {
                    Text(error).font(.caption).foregroundStyle(.red)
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
