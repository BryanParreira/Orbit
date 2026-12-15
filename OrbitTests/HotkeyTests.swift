import Carbon.HIToolbox
import Foundation
import Testing
@testable import Orbit

@Suite(.serialized)
@MainActor
struct HotkeyTests {
    @Test func aBareKeyIsNotAShortcut() {
        #expect(!Hotkey(keyCode: 0, modifiers: 0, label: "a").isAcceptable)
        #expect(!Hotkey(keyCode: 0, modifiers: UInt32(shiftKey), label: "a").isAcceptable)
        #expect(Hotkey(keyCode: 0, modifiers: UInt32(controlKey | optionKey), label: "o").isAcceptable)
        #expect(Hotkey(keyCode: 0, modifiers: UInt32(controlKey | optionKey | cmdKey), label: "o").display == "⌃⌥⌘O")
    }

    @Test func shortcutsAreSavedAndEachCombinationDoesOneThing() throws {
        let suite = "orbit-hotkey-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = GlobalHotkeys(defaults: defaults)
        // an unusual combination, so registering it with the system can't collide with anything
        let key = Hotkey(keyCode: UInt32(kVK_F19), modifiers: UInt32(controlKey | optionKey | cmdKey | shiftKey), label: "F19")
        store.set(key, for: .showOrbit)
        store.set(key, for: .suspendAll)
        #expect(store.hotkeys[.showOrbit] == nil, "the newer assignment wins")
        #expect(store.hotkeys[.suspendAll] == key)
        store.set(Hotkey(keyCode: 0, modifiers: 0, label: "a"), for: .showOrbit)
        #expect(store.hotkeys[.showOrbit] == nil, "an unacceptable combination is ignored")

        let reloaded = GlobalHotkeys(defaults: defaults)
        #expect(reloaded.hotkeys[.suspendAll] == key)
        store.set(nil, for: .suspendAll)
        #expect(GlobalHotkeys(defaults: defaults).hotkeys.isEmpty)
    }
}

struct ProcessMatchingTests {
    @Test func eachMachineTakesTheServiceThatStartedWithIt() {
        let t = Date()
        let a = (id: UUID(), startedAt: t), b = (id: UUID(), startedAt: t.addingTimeInterval(60)), c = (id: UUID(), startedAt: t.addingTimeInterval(500))
        let services = [
            ProcessUsage.VirtualizationService(pid: 11, started: t.addingTimeInterval(-2)),
            ProcessUsage.VirtualizationService(pid: 22, started: t.addingTimeInterval(59)),
            ProcessUsage.VirtualizationService(pid: 33, started: t.addingTimeInterval(-3000)),   // another app's machine
        ]
        let matches = ProcessUsage.match(starts: [b, a, c], to: services)
        #expect(matches[a.id] == 11)
        #expect(matches[b.id] == 22)
        #expect(matches[c.id] == nil, "a machine with no service near its start gets none rather than a wrong one")
    }

    @Test func findsOwnProcessUsage() {
        #expect(ProcessUsage.sample(pid: getpid()) != nil)
        _ = ProcessUsage.virtualizationServices()   // must not crash whether or not any run
    }
}
