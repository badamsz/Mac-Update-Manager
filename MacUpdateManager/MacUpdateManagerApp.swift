import SwiftUI

@main
struct MacUpdateManagerApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        Window("Mac Update Manager", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 1000, minHeight: 520)
                .task { await model.checkIfNeeded() }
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
    }
}
