import AppKit
import Carbon.HIToolbox
import Observation
import SwiftUI

/// A key combination that works from any app. Needs no privacy permission: it is registered
/// with the system, which tells Orbit only when exactly this combination is pressed.
struct Hotkey: Codable, Hashable {
    var keyCode: UInt32
    /// Carbon modifier mask (cmdKey, optionKey, controlKey, shiftKey).
    var modifiers: UInt32
    /// The key as typed, for display ("O", "Space").
    var label: String

    /// A bare letter would fire while typing, so a combination needs ⌘, ⌃ or ⌥.
    var isAcceptable: Bool {
        modifiers & UInt32(cmdKey | controlKey | optionKey) != 0
    }

    var display: String {
        var text = ""
        if modifiers & UInt32(controlKey) != 0 { text += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { text += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { text += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { text += "⌘" }
        return text + label.uppercased()
    }

    static func carbonModifiers(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var mask: UInt32 = 0
        if flags.contains(.command) { mask |= UInt32(cmdKey) }
        if flags.contains(.option) { mask |= UInt32(optionKey) }
        if flags.contains(.control) { mask |= UInt32(controlKey) }
        if flags.contains(.shift) { mask |= UInt32(shiftKey) }
        return mask
    }

    init(keyCode: UInt32, modifiers: UInt32, label: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.label = label
    }

    init?(event: NSEvent) {
        let label: String
        switch Int(event.keyCode) {
        case kVK_Space: label = "Space"
        case kVK_Return: label = "Return"
        case kVK_Tab: label = "Tab"
        default: label = event.charactersIgnoringModifiers?.uppercased() ?? ""
        }
        guard !label.isEmpty else { return nil }
        self.init(keyCode: UInt32(event.keyCode), modifiers: Self.carbonModifiers(event.modifierFlags), label: label)
    }
}

enum HotkeyAction: String, CaseIterable, Identifiable, Codable {
    case showOrbit
    case resumeLastMachine
    case suspendAll

    var id: String { rawValue }

    var title: String {
        switch self {
        case .showOrbit: "Show Orbit"
        case .resumeLastMachine: "Start or Show the Last Machine"
        case .suspendAll: "Suspend All Running Machines"
        }
    }
}

@Observable
@MainActor
final class GlobalHotkeys {
    static let shared = GlobalHotkeys()
    static let defaultsKey = "globalHotkeys"

    private(set) var hotkeys: [HotkeyAction: Hotkey] = [:]
    @ObservationIgnored private var refs: [HotkeyAction: EventHotKeyRef] = [:]
    @ObservationIgnored private var handler: EventHandlerRef?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored var perform: (HotkeyAction) -> Void = { _ in }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.defaultsKey),
           let saved = try? JSONDecoder().decode([String: Hotkey].self, from: data) {
            for (key, value) in saved {
                if let action = HotkeyAction(rawValue: key), value.isAcceptable { hotkeys[action] = value }
            }
        }
    }

    /// Register what was saved. Called once at launch.
    func start() {
        installHandler()
        for action in hotkeys.keys { register(action) }
    }

    func set(_ hotkey: Hotkey?, for action: HotkeyAction) {
        unregister(action)
        if let hotkey, hotkey.isAcceptable {
            // a combination does one thing
            for (other, existing) in hotkeys where other != action && existing == hotkey { unregister(other); hotkeys[other] = nil }
            hotkeys[action] = hotkey
            register(action)
        } else {
            hotkeys[action] = nil
        }
        let encoded = Dictionary(uniqueKeysWithValues: hotkeys.map { ($0.key.rawValue, $0.value) })
        defaults.set(try? JSONEncoder().encode(encoded), forKey: Self.defaultsKey)
    }

    // MARK: - Carbon

    private static let signature: OSType = 0x4F524254   // "ORBT"

    private func installHandler() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &id)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { GlobalHotkeys.shared.fire(id: id.id) }
            }
            return noErr
        }, 1, &spec, nil, &handler)
    }

    private func register(_ action: HotkeyAction) {
        guard let hotkey = hotkeys[action], let index = HotkeyAction.allCases.firstIndex(of: action) else { return }
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: Self.signature, id: UInt32(index + 1))
        if RegisterEventHotKey(hotkey.keyCode, hotkey.modifiers, id, GetApplicationEventTarget(), 0, &ref) == noErr, let ref {
            refs[action] = ref
        }
    }

    private func unregister(_ action: HotkeyAction) {
        if let ref = refs.removeValue(forKey: action) { UnregisterEventHotKey(ref) }
    }

    fileprivate func fire(id: UInt32) {
        let cases = HotkeyAction.allCases
        guard id >= 1, Int(id) <= cases.count else { return }
        perform(cases[Int(id) - 1])
    }
}

/// What each shortcut does.
@MainActor
enum HotkeyActions {
    static func perform(_ action: HotkeyAction, library: VMLibrary = .shared) {
        switch action {
        case .showOrbit:
            AppRouter.shared.showLibrary()
        case .resumeLastMachine:
            guard let vm = library.vms.filter({ !$0.config.isTemplate && $0.config.lastRunAt != nil })
                .max(by: { ($0.config.lastRunAt ?? .distantPast) < ($1.config.lastRunAt ?? .distantPast) }) else {
                AppRouter.shared.showLibrary()
                return
            }
            AppRouter.shared.showLibrary()
            AppRouter.shared.selection = vm.id
            if vm.state == .stopped { Task { await vm.start() } }
        case .suspendAll:
            Task { await library.stopAll(suspending: true) }
        }
    }
}

/// A button that records the next key combination pressed.
struct HotkeyRecorder: View {
    let action: HotkeyAction
    @State private var hotkeys = GlobalHotkeys.shared
    @State private var isRecording = false
    @State private var monitor: Any?

    var body: some View {
        HStack(spacing: 6) {
            Button(isRecording ? "Press keys…" : (hotkeys.hotkeys[action]?.display ?? "Record Shortcut")) {
                isRecording ? stop() : start()
            }
            .frame(minWidth: 120)
            if hotkeys.hotkeys[action] != nil {
                Button("Clear", systemImage: "xmark.circle.fill") { hotkeys.set(nil, for: action) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
            }
        }
        .onDisappear { stop() }
    }

    private func start() {
        isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == UInt16(kVK_Escape) { stop(); return nil }
            if let key = Hotkey(event: event), key.isAcceptable {
                hotkeys.set(key, for: action)
                stop()
            } else {
                NSSound.beep()
            }
            return nil
        }
    }

    private func stop() {
        isRecording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
