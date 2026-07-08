import SwiftUI

@main
struct DictationApp: App {
    var body: some Scene {
        MenuBarExtra {
            // TODO(Task 11): replace with the real composition root —
            // inject `.environmentObject(controller)` / `.environmentObject(settings)`
            // and a single shared HotkeyManager instance. This call only
            // satisfies MenuBarView's non-EnvironmentObject init params so
            // Task 10 compiles standalone; see task-10-report.md.
            MenuBarView(keychain: .shared, hotkeyManager: HotkeyManager())
        } label: {
            Image(systemName: "waveform.circle")
        }
        .menuBarExtraStyle(.window)
    }
}
