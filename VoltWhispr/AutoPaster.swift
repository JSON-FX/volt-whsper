import Foundation
import CoreGraphics
@preconcurrency import ApplicationServices
import AppKit

/// Pastes into the frontmost app by synthesizing a ⌘V keystroke. Requires
/// Accessibility permission (System Settings → Privacy & Security →
/// Accessibility); `isTrusted` reflects whether it has been granted.
protocol KeystrokePasting: Sendable {
    var isTrusted: Bool { get }
    func paste()
}

struct SystemPaster: KeystrokePasting {
    var isTrusted: Bool { AXIsProcessTrusted() }

    func paste() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let vKeyCode: CGKeyCode = 9  // kVK_ANSI_V
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: false)
        else { return }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
    }
}

/// Shows the system Accessibility permission prompt if not yet granted.
@discardableResult
func requestAccessibilityPrompt() -> Bool {
    let option = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
    return AXIsProcessTrustedWithOptions([option: true] as CFDictionary)
}

/// Opens System Settings → Privacy & Security → Accessibility.
func openAccessibilitySettings() {
    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
        NSWorkspace.shared.open(url)
    }
}
