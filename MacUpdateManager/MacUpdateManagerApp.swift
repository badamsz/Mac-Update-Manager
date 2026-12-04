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
            CommandGroup(after: .appInfo) {
                Button("Check for Updates") {
                    Task { await model.check() }
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(model.isChecking)

                Button("Install Command-Line Tool\u{2026}") {
                    CommandLineTool.installWithAlert()
                }
            }
        }
    }
}
