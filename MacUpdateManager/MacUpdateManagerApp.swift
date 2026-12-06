import AppKit
import SwiftUI

@main
struct MacUpdateManagerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("Mac Update Manager", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 1000, minHeight: 520)
                .task {
                    appDelegate.model = model
                    await model.checkIfNeeded()
                }
        }
        // Wide enough for every column of the list plus the sidebar and the
        // inspector without truncating. macOS remembers the size you choose
        // after the first launch.
        .defaultSize(width: 1440, height: 820)
        .commands {
            HelpCommands()
            CommandGroup(after: .appInfo) {
                Button("Check for Updates") {
                    Task { await model.check() }
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(model.isChecking)

                Button("Check for a New Version of Mac Update Manager\u{2026}") {
                    model.showMainWindow()
                    Task { await model.checkForAppUpdate(userInitiated: true) }
                }
                .disabled(model.isCheckingAppUpdate)

                Button("Install Command-Line Tool\u{2026}") {
                    CommandLineTool.installWithAlert()
                }

                Divider()

                Button("Check App Management Permission") {
                    Task {
                        let status = await model.checkAppManagement()
                        model.alertMessage = switch status {
                        case .granted: "App Management is on: Mac Update Manager can replace apps."
                        case .denied: "App Management is off. Turn on Mac Update Manager in System Settings › Privacy & Security › App Management, then reopen it."
                        case .unknown: "Couldn't test App Management: no app here belongs to your account. Updates may ask for it the first time."
                        }
                    }
                }

                Button("Open App Management Settings\u{2026}") {
                    model.openAppManagementSettings()
                }
            }
            CommandGroup(after: .newItem) {
                Button(model.selectedResult.map { "Open \($0.app.name)" } ?? "Open Selected App") {
                    if let app = model.selectedResult?.app { model.launch(app) }
                }
                .keyboardShortcut("o", modifiers: .command)
                .disabled(model.selectedResult == nil || model.section == .history || model.section == .tools)
            }
        }

        Window("Mac Update Manager Help", id: "help") {
            HelpView()
        }
        .defaultSize(width: 900, height: 620)

        Settings {
            SettingsView()
                .environment(model)
        }

        MenuBarExtra(isInserted: Binding(get: { model.settings.showInMenuBar },
                                         set: { model.settings.showInMenuBar = $0 })) {
            MenuBarView()
                .environment(model)
                .onAppear { appDelegate.model = model }
        } label: {
            MenuBarLabel()
                .environment(model)
                .task { appDelegate.model = model }
        }
        .menuBarExtraStyle(.window)
    }
}

/// Keeps the app running in the menu bar after the window closes, and
/// starts without a window when launched as a login item.
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?
    /// Set before any window appears; read once by the main window.
    nonisolated(unsafe) private static var launchedAtLogin = false

    static func consumeLoginLaunch() -> Bool {
        defer { launchedAtLogin = false }
        return launchedAtLogin
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        let event = NSAppleEventManager.shared().currentAppleEvent
        Self.launchedAtLogin = event?.eventID == AEEventID(kAEOpenApplication)
            && event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        MainActor.assumeIsolated { !(model?.settings.showInMenuBar ?? true) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { MainActor.assumeIsolated { model?.showMainWindow() } }
        return true
    }
}
