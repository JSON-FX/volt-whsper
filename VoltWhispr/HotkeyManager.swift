import AppKit
import Carbon.HIToolbox
import os

enum CarbonModifierTranslator {
    static func carbonModifiers(from cocoa: NSEvent.ModifierFlags) -> UInt32 {
        var carbon: UInt32 = 0
        if cocoa.contains(.command) { carbon |= UInt32(cmdKey) }
        if cocoa.contains(.option)  { carbon |= UInt32(optionKey) }
        if cocoa.contains(.control) { carbon |= UInt32(controlKey) }
        if cocoa.contains(.shift)   { carbon |= UInt32(shiftKey) }
        return carbon
    }
}

/// Registers a single global hotkey via Carbon. Re-registration is supported
/// (unregister + register) so the hotkey is configurable at runtime.
final class HotkeyManager {
    var onHotkey: (() -> Void)?

    private var hotKeyRef: EventHotKeyRef?
    private var eventHandler: EventHandlerRef?
    private let signature: OSType = 0x564C5457 // 'VLTW'
    private static let log = Logger(subsystem: "com.voltcontent.voltwhispr", category: "hotkey")

    func register(_ config: HotkeyConfig) {
        unregister()

        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                      eventKind: UInt32(kEventHotKeyPressed))
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let installStatus = InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let userData else { return noErr }
            let manager = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
            manager.onHotkey?()
            return noErr
        }, 1, &eventType, selfPtr, &eventHandler)
        if installStatus != noErr {
            Self.log.warning("Failed to install hotkey event handler: OSStatus \(installStatus)")
        }

        let hotKeyID = EventHotKeyID(signature: signature, id: 1)
        let registerStatus = RegisterEventHotKey(config.keyCode, config.modifiers, hotKeyID,
                            GetApplicationEventTarget(), 0, &hotKeyRef)
        if registerStatus != noErr {
            Self.log.warning("Failed to register hotkey (keyCode=\(config.keyCode), modifiers=\(config.modifiers)): OSStatus \(registerStatus)")
        }
    }

    func unregister() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef); self.hotKeyRef = nil }
        if let eventHandler { RemoveEventHandler(eventHandler); self.eventHandler = nil }
    }

    deinit { unregister() }
}
