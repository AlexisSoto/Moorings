import AppKit
import Carbon.HIToolbox
import SwiftUI
import VigieCore

/// A key combination that works from any app.
struct Shortcut: Codable, Hashable {
    var key: UInt32
    /// Carbon flags, the ones `RegisterEventHotKey` takes.
    var modifiers: UInt32
    var label: String

    static let standard = Shortcut(key: UInt32(kVK_ANSI_S), modifiers: UInt32(controlKey | optionKey), label: "⌃⌥S")

    /// Nil without ⌘, ⌃ or ⌥: the key could no longer be typed anywhere.
    init?(_ event: NSEvent) {
        let flags = event.modifierFlags
        guard !flags.isDisjoint(with: [.command, .control, .option]) else { return nil }
        let known: [(NSEvent.ModifierFlags, Int, String)] = [
            (.control, controlKey, "⌃"), (.option, optionKey, "⌥"), (.shift, shiftKey, "⇧"), (.command, cmdKey, "⌘")
        ]
        let pressed = known.filter { flags.contains($0.0) }
        key = UInt32(event.keyCode)
        modifiers = UInt32(pressed.reduce(0) { $0 | $1.1 })
        let names = [
            kVK_Space: tr("Espace"), kVK_Return: "↩", kVK_Tab: "⇥", kVK_LeftArrow: "←", kVK_RightArrow: "→",
            kVK_UpArrow: "↑", kVK_DownArrow: "↓"
        ]
        let name = names[Int(event.keyCode)] ?? event.characters(byApplyingModifiers: [])?.uppercased() ?? "?"
        label = pressed.map(\.2).joined() + name
    }

    private init(key: UInt32, modifiers: UInt32, label: String) {
        self.key = key
        self.modifiers = modifiers
        self.label = label
    }
}

/// Registers the shortcut with the system; needs no accessibility permission.
@MainActor
final class HotKey: ObservableObject {
    @Published private(set) var shortcut = Stored.shortcut
    /// Another app already holds the combination.
    @Published private(set) var isRefused = false
    private let action: () -> Void
    private var reference: EventHotKeyRef?

    init(action: @escaping () -> Void) {
        self.action = action
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
            let hotKey = Unmanaged<HotKey>.fromOpaque(context!).takeUnretainedValue()
            MainActor.assumeIsolated { hotKey.action() }
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), nil)
        register()
    }

    func set(_ shortcut: Shortcut?) {
        self.shortcut = shortcut
        Stored.shortcut = shortcut
        register()
    }

    /// While a new combination is typed, the current one must reach the settings window.
    func suspend() {
        if let reference { UnregisterEventHotKey(reference) }
        reference = nil
    }

    func register() {
        suspend()
        isRefused = false
        guard let shortcut else { return }
        let id = EventHotKeyID(signature: OSType(0x5342_4152), id: 1)
        isRefused = RegisterEventHotKey(
            shortcut.key, shortcut.modifiers, id, GetApplicationEventTarget(), 0, &reference) != noErr
    }
}

struct ShortcutField: View {
    @ObservedObject var hotKey: HotKey
    @State private var monitor: Any?

    var body: some View {
        HStack(spacing: 6) {
            Button { monitor == nil ? record() : finish() } label: {
                Text(monitor != nil ? tr("Tape le raccourci…") : hotKey.shortcut?.label ?? tr("Aucun")).frame(minWidth: 96)
            }
            if hotKey.shortcut != nil, monitor == nil {
                IconButton("xmark.circle.fill", "Supprimer le raccourci") { hotKey.set(nil) }
            }
        }
        .onDisappear { if monitor != nil { finish() } }
    }

    private func record() {
        hotKey.suspend()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == UInt16(kVK_Escape) {
                finish()
            } else if let shortcut = Shortcut(event) {
                finish()
                hotKey.set(shortcut)
            } else {
                NSSound.beep()
            }
            return nil
        }
    }

    private func finish() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        hotKey.register()
    }
}
