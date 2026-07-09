import Foundation
import AppKit
import ApplicationServices

/// Reads the frontmost app's on-screen text so cleanup can match its
/// names/terms/spellings and tone. Injected into DictationController so tests
/// can substitute a mock.
protocol AppContextReading {
    /// Returns bounded on-screen text for the frontmost app IF its bundle id is
    /// in `allowlist`; nil otherwise, or when Accessibility isn't trusted, or
    /// when nothing useful is found. Never throws, never blocks indefinitely.
    func readContext(allowlist: Set<String>) -> AppContext?
}

/// Production reader backed by AXUIElement. Requires Accessibility permission
/// (already granted for auto-paste). Bounded traversal so a huge UI tree can't
/// hang the stop.
struct AXAppContextReader: AppContextReading {
    var budget = 2000
    var maxNodes = 400

    func readContext(allowlist: Set<String>) -> AppContext? {
        guard AXIsProcessTrusted() else { return nil }
        guard let app = NSWorkspace.shared.frontmostApplication,
              let bundleID = app.bundleIdentifier,
              allowlist.contains(bundleID) else { return nil }
        let appName = app.localizedName ?? bundleID
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        // Cap every AX call on this element tree so a momentarily unresponsive
        // app (e.g. Xcode indexing, a beachballing app) can't block the
        // synchronous cross-process IPC indefinitely; node/char caps only
        // bound call count, not call duration.
        AXUIElementSetMessagingTimeout(appElement, 0.25)

        let focused = Self.focusedText(appElement)
        let surrounding = Self.windowText(appElement, maxNodes: maxNodes, maxChars: budget * 2)
        return AppContext.make(appName: appName, bundleID: bundleID,
                               focused: focused, surrounding: surrounding, budget: budget)
    }

    // MARK: - AX helpers

    private static func stringValue(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func elementValue(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let v = value, CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success,
              let arr = value as? [AXUIElement] else { return [] }
        return arr
    }

    private static func focusedText(_ app: AXUIElement) -> String {
        guard let focused = elementValue(app, kAXFocusedUIElementAttribute as String) else { return "" }
        return stringValue(focused, kAXValueAttribute as String)
            ?? stringValue(focused, kAXSelectedTextAttribute as String)
            ?? ""
    }

    /// Bounded depth-first walk of the focused window collecting static-text
    /// and text-area values — the visible thread/context.
    private static func windowText(_ app: AXUIElement, maxNodes: Int, maxChars: Int) -> String {
        guard let window = elementValue(app, kAXFocusedWindowAttribute as String)
                ?? elementValue(app, kAXMainWindowAttribute as String) else { return "" }
        var out = ""
        var visited = 0
        var stack = [window]
        while let el = stack.popLast(), visited < maxNodes, out.count < maxChars {
            visited += 1
            let role = stringValue(el, kAXRoleAttribute as String)
            if role == (kAXStaticTextRole as String) || role == (kAXTextAreaRole as String) {
                if let t = stringValue(el, kAXValueAttribute as String) ?? stringValue(el, kAXTitleAttribute as String),
                   !t.isEmpty {
                    let remaining = maxChars - out.count
                    if remaining <= 0 { break }
                    out += String(t.prefix(remaining)) + "\n"
                }
            }
            stack.append(contentsOf: children(el))
        }
        return out
    }
}
