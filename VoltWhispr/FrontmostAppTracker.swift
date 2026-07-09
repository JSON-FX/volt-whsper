import Foundation
import AppKit

/// Continuously tracks the most recently activated application OTHER than
/// Volt Whispr itself. The Settings popover activates Volt Whispr, so a live
/// `NSWorkspace.frontmostApplication` read from a popover button would always
/// return Volt Whispr — this remembers the app the user was actually in.
@MainActor
final class FrontmostAppTracker: ObservableObject {
    struct App: Equatable { let name: String; let bundleID: String }

    @Published private(set) var lastApp: App?
    // NSObjectProtocol isn't Sendable, and `deinit` is always nonisolated (it
    // can't hop to MainActor), so a plain MainActor-isolated stored property
    // can't be read there. Safe as nonisolated(unsafe): written once in
    // init() and only ever touched again in deinit(), when no other
    // reference to self exists to race with it.
    private nonisolated(unsafe) var observer: NSObjectProtocol?

    init() {
        let selfID = Bundle.main.bundleIdentifier ?? ""
        // Seed with the current frontmost (if it isn't us) so the very first
        // popover open already has a value.
        if let front = NSWorkspace.shared.frontmostApplication,
           let id = front.bundleIdentifier, id != selfID {
            lastApp = App(name: front.localizedName ?? id, bundleID: id)
        }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let id = app.bundleIdentifier, id != selfID else { return }
            let name = app.localizedName ?? id
            // Hop to the main actor to publish. Safer than `assumeIsolated`
            // (which hard-traps if the block ever runs off the main actor's
            // executor), and updating @Published state asynchronously avoids
            // re-entering SwiftUI's update graph from inside the notification.
            Task { @MainActor in self?.lastApp = App(name: name, bundleID: id) }
        }
    }

    deinit {
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    }
}
