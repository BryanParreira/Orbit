import AppKit
import Foundation
import Testing
@testable import Orbit

/// The AppleScript dictionary and the objects behind it. (Sending real Apple events needs the
/// user's Automation consent, so these check the definition and the lookups directly.)
@Suite(.serialized)
@MainActor
struct ScriptingTests {
    @Test func dictionaryDeclaresTheCommandsAndTheirClasses() throws {
        let url = try #require(Bundle.main.url(forResource: "Orbit", withExtension: "sdef"))
        let text = try String(contentsOf: url, encoding: .utf8)
        let xml = try XMLDocument(xmlString: text, options: [.nodeLoadExternalEntitiesNever])
        let commands = try xml.nodes(forXPath: "//command").compactMap { ($0 as? XMLElement)?.attribute(forName: "name")?.stringValue }
        #expect(Set(commands) == ["start", "suspend", "shut down", "take snapshot"])
        // every Cocoa class the dictionary names exists, or scripting would fail at run time
        let classes = try xml.nodes(forXPath: "//cocoa/@class").compactMap(\.stringValue)
        for name in classes { #expect(NSClassFromString(name) != nil, "\(name) is missing") }
    }

    @Test func machinesAreFoundByNameAndByID() {
        let library = VMLibrary.shared
        let app = NSApplication.shared
        let names = app.scriptMachines.map(\.name)
        #expect(names.count == library.vms.count)
        guard let first = library.vms.first else { return }
        #expect(app.valueInScriptMachines(withUniqueID: first.id.uuidString)?.name == first.config.name)
        #expect(app.valueInScriptMachines(withName: first.config.name.uppercased())?.uniqueID == first.id.uuidString)
        #expect(app.valueInScriptMachines(withName: "no such machine \(UUID())") == nil)
        #expect(app.valueInScriptMachines(withUniqueID: "not-a-uuid") == nil)
    }

    @Test func everyStateHasAScriptName() {
        let all: [VMState] = [.stopped, .starting, .running, .pausing, .paused, .resuming, .saving, .restoring, .stopping, .installing]
        let names = Set(all.map(OrbitScriptMachine.name(of:)))
        #expect(names == ["stopped", "starting", "running", "paused", "stopping", "installing"])
    }
}
