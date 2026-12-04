import SwiftUI

@main
struct MacUpdateManagerApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        Window("Mac Update Manager", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 860, minHeight: 480)
                .task { await model.checkIfNeeded() }
        }
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates") {
                    Task { await model.check() }
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(model.isChecking)
            }
        }
    }
}
