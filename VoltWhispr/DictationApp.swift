import SwiftUI

@main
struct DictationApp: App {
    var body: some Scene {
        MenuBarExtra {
            MenuBarView()
        } label: {
            Image(systemName: "waveform.circle")
        }
        .menuBarExtraStyle(.window)
    }
}
