import AppKit
import Carbon.HIToolbox
import SwiftUI

struct Hotkey: Equatable {
    var keyCode: UInt32
    /// Carbon modifier mask.
    var modifiers: UInt32
    var label: String

    init(keyCode: UInt32, modifiers: UInt32, label: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.label = label
    }

    /// "keyCode,modifiers,label". An empty or broken value means "no hotkey".
    init?(rawValue: String) {
        let parts = rawValue.split(separator: ",", maxSplits: 2).map(String.init)
        guard parts.count == 3, let keyCode = UInt32(parts[0]), let modifiers = UInt32(parts[1]) else { return nil }
        self.init(keyCode: keyCode, modifiers: modifiers, label: parts[2])
    }

    var rawValue: String { "\(keyCode),\(modifiers),\(label)" }
}

extension NSEvent.ModifierFlags {
    var carbon: UInt32 {
        var mask = 0
        if contains(.control) { mask |= controlKey }
        if contains(.option) { mask |= optionKey }
        if contains(.shift) { mask |= shiftKey }
        if contains(.command) { mask |= cmdKey }
        return UInt32(mask)
    }

    var symbols: String {
        (contains(.control) ? "⌃" : "") + (contains(.option) ? "⌥" : "")
            + (contains(.shift) ? "⇧" : "") + (contains(.command) ? "⌘" : "")
    }
}

/// System-wide hotkeys through Carbon: the only API for them that needs no Accessibility permission.
@MainActor
final class HotkeyCenter {
    static let shared = HotkeyCenter()

    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var handlers: [UInt32: () -> Void] = [:]

    private init() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var pressed = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &pressed)
            let id = pressed.id
            MainActor.assumeIsolated { HotkeyCenter.shared.handlers[id]?() }
            return noErr
        }, 1, &spec, nil, nil)
    }

    func set(id: UInt32, hotkey: Hotkey?, handler: @escaping () -> Void) {
        if let old = refs.removeValue(forKey: id) { UnregisterEventHotKey(old) }
        handlers[id] = handler
        guard let hotkey else { return }
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x484F_4853), id: id) // "HOHS"
        RegisterEventHotKey(hotkey.keyCode, hotkey.modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref)
        refs[id] = ref
    }
}

/// A button that records the next key combination. Esc cancels, Delete clears.
struct HotkeyRecorder: View {
    @Binding var hotkey: Hotkey?
    @State private var monitor: Any?

    var body: some View {
        Button(monitor != nil ? "Press keys…" : hotkey?.label ?? "Record") {
            monitor == nil ? start() : stop()
        }
        .onDisappear(perform: stop)
    }

    private func start() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection([.control, .option, .shift, .command])
            if event.keyCode == UInt16(kVK_Escape) {
                stop()
            } else if event.keyCode == UInt16(kVK_Delete) {
                hotkey = nil
                stop()
            } else if !flags.subtracting(.shift).isEmpty {
                // Without ⌃, ⌥ or ⌘ the hotkey would swallow ordinary typing in every app.
                let key = event.charactersIgnoringModifiers?.uppercased() ?? "?"
                hotkey = Hotkey(keyCode: UInt32(event.keyCode), modifiers: flags.carbon, label: flags.symbols + key)
                stop()
            }
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
