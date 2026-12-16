import AppKit
import Carbon.HIToolbox
import SwiftUI

/// A global shortcut. `sides` holds the device-dependent modifier bits (left or right key)
/// that must be down, so "left Control" and "right Control" are different shortcuts.
struct HotKeyCombo: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt            // NSEvent.ModifierFlags, device-independent part
    var sides: UInt                // NX_DEVICE*KEYMASK bits
    var keyLabel: String

    // Device-dependent modifier bits (IOKit's NX_DEVICE*KEYMASK).
    static let leftControl: UInt = 0x0001, leftShift: UInt = 0x0002, rightShift: UInt = 0x0004
    static let leftCommand: UInt = 0x0008, rightCommand: UInt = 0x0010
    static let leftOption: UInt = 0x0020, rightOption: UInt = 0x0040, rightControl: UInt = 0x2000
    static let sideMask: UInt = 0x207F

    /// Left Control + left Command + left Shift + Return.
    static let defaultCombo = HotKeyCombo(
        keyCode: UInt32(kVK_Return),
        modifiers: NSEvent.ModifierFlags([.control, .command, .shift]).rawValue,
        sides: leftControl | leftCommand | leftShift,
        keyLabel: "↩")

    var flags: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: modifiers) }

    var carbonModifiers: UInt32 {
        var m: UInt32 = 0
        if flags.contains(.command) { m |= UInt32(cmdKey) }
        if flags.contains(.option) { m |= UInt32(optionKey) }
        if flags.contains(.control) { m |= UInt32(controlKey) }
        if flags.contains(.shift) { m |= UInt32(shiftKey) }
        return m
    }

    var display: String {
        func part(_ flag: NSEvent.ModifierFlags, _ symbol: String, left: UInt, right: UInt) -> String? {
            guard flags.contains(flag) else { return nil }
            let side = sides & left != 0 && sides & right == 0 ? "Left " :
                       sides & right != 0 && sides & left == 0 ? "Right " : ""
            return side + symbol
        }
        let parts = [part(.control, "⌃", left: Self.leftControl, right: Self.rightControl),
                     part(.option, "⌥", left: Self.leftOption, right: Self.rightOption),
                     part(.shift, "⇧", left: Self.leftShift, right: Self.rightShift),
                     part(.command, "⌘", left: Self.leftCommand, right: Self.rightCommand)].compactMap { $0 }
        return (parts + [keyLabel]).joined(separator: " ")
    }

    /// True when the required left/right keys are the ones held right now.
    func sidesMatchCurrentState() -> Bool {
        let now = UInt(CGEventSource.flagsState(.combinedSessionState).rawValue) & Self.sideMask
        return now & sides == sides
    }

    static func from(event: NSEvent) -> HotKeyCombo? {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard !mods.isEmpty else { return nil }
        return HotKeyCombo(keyCode: UInt32(event.keyCode), modifiers: mods.rawValue,
                           sides: event.modifierFlags.rawValue & sideMask,
                           keyLabel: label(for: event))
    }

    private static func label(for event: NSEvent) -> String {
        switch Int(event.keyCode) {
        case kVK_Return: return "↩"
        case kVK_Space: return "Space"
        case kVK_Tab: return "⇥"
        case kVK_Delete: return "⌫"
        case kVK_Escape: return "⎋"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        default: return (event.charactersIgnoringModifiers ?? "?").uppercased()
        }
    }
}

/// Registers one global shortcut with Carbon and calls `onPress` when it fires.
final class HotKeyManager {
    static let shared = HotKeyManager()
    var onPress: (() -> Void)?
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var combo: HotKeyCombo?

    func register(_ combo: HotKeyCombo) {
        unregister()
        self.combo = combo
        if handler == nil {
            var specs = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                         EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                if GetEventKind(event) == UInt32(kEventHotKeyPressed) { HotKeyManager.shared.pressed() }
                else { HotKeyManager.shared.released() }
                return noErr
            }, 2, &specs, nil, &handler)
        }
        let id = EventHotKeyID(signature: OSType(0x5044_4144), id: 1) // "PDAD"
        RegisterEventHotKey(combo.keyCode, combo.carbonModifiers, id, GetApplicationEventTarget(), 0, &ref)
    }

    func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
    }

    /// Held keys auto-repeat the "pressed" event; one physical press must toggle exactly once.
    private var isDown = false

    private func pressed() {
        guard !isDown else { return }
        guard let combo, combo.sidesMatchCurrentState() else { return }
        isDown = true
        DispatchQueue.main.async { self.onPress?() }
    }

    private func released() { isDown = false }
}

/// Settings control: click, then press the new shortcut. Escape cancels.
struct HotKeyRecorder: View {
    @Binding var combo: HotKeyCombo
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        HStack {
            Button(recording ? "Press shortcut…" : combo.display) { recording ? stop() : start() }
                .frame(minWidth: 220)
            Button("Reset") { combo = .defaultCombo }
                .disabled(combo == .defaultCombo)
        }
        .onDisappear(perform: stop)
    }

    private func start() {
        recording = true
        HotKeyManager.shared.unregister()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == UInt16(kVK_Escape) { stop(); return nil }
            if let new = HotKeyCombo.from(event: event) { combo = new; stop() }
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
        HotKeyManager.shared.register(combo)
    }
}
