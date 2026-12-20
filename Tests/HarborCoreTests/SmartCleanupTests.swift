import Foundation
import Testing
@testable import HarborCore

private struct Offline: CommandRunning {
    func run(_ tool: Tool, _ arguments: [String]) throws -> Data {
        guard tool == .simulator else { throw HarborError("Offline") }
        switch arguments {
        case ["list", "devices", "-j"]:
            return Data(#"{"devices":{"iOS-18-1":[{"name":"Phone","state":"Booted","udid":"12345678-1000-2000-3000-0123456789AB"}]}}"#.utf8)
        case ["list", "runtimes", "-j"]: return Data(#"{"runtimes":[]}"#.utf8)
        case ["runtime", "list", "-j"]: return Data("{}".utf8)
        default: Issue.record("Unexpected command"); throw HarborError("Unexpected command")
        }
    }
}

@Test func smartScanSurvivesUnavailableToolsAndKeepsResourcesSeparate() async throws {
    let box = try Sandbox()
    let file = try box.file("Library/Caches/example.notes/data")
    let journal = Journal(directory: box.home.appending(path: "history"))
    try journal.prepare()
    let receipt = Receipt(id: UUID(), date: Date(), title: "Test", bytes: 42, original: box.apps.appending(path: "Test.app"),
                          trashed: box.home.appending(path: ".Trash/Test.app"), identity: nil, batchID: UUID(), bundleID: "example.notes")
    try journal.save([receipt])
    let scan = SmartCleanup(inventory: box.inventory, resources: Resources(cli: Offline(), home: box.home), journal: journal)
    let result = try await scan.scan(downloads: false, projects: []) { _,_,_ in }
    #expect(result.notes.contains { $0.contains("Docker") && $0.contains("Offline") })
    let matches = result.items.filter { $0.id == file.deletingLastPathComponent().path }
    #expect(matches.count == 1 && matches.first?.smartSource == .leftovers)
    let device = try #require(result.items.first { $0.smartSource == .simulators })
    #expect(device.blockedReason != nil)
    #expect(await Cleanup(resources: Resources(cli: Offline())).perform([device]).completedIDs.isEmpty)
}

@Test func smartScanCancellationStopsBeforeStartingSource() async throws {
    let box = try Sandbox()
    let scan = SmartCleanup(inventory: box.inventory, resources: Resources(cli: Offline(), home: box.home),
                            journal: Journal(directory: box.home))
    let task = Task {
        try await scan.scan(downloads: false, projects: []) { step, _, _ in
            #expect(step == 0)
            withUnsafeCurrentTask { $0?.cancel() }
        }
    }
    await #expect(throws: CancellationError.self) { try await task.value }
}

@Test func smartResultsKeepSpecificPathsAndStrongestProtection() throws {
    let box = try Sandbox()
    let file = try box.file("a/b/c")
    let alias = box.home.appending(path: "alias")
    try FileManager.default.linkItem(at: file, to: alias)
    func candidate(_ url: URL) throws -> Candidate {
        Candidate(title: "Test", subtitle: "", icon: "", bytes: 400, risk: .cache,
                  operation: .trash(url, try Trash().identity(url)))
    }
    let item = try candidate(file)
    var owner = item
    owner.leftoverID = "example.notes"
    owner.smartSource = .leftovers
    var blocked = item
    blocked.blockedReason = "Busy"
    let paths = try [candidate(file.deletingLastPathComponent()), item, blocked, owner, candidate(alias)]
    for ordering in [paths, Array(paths.reversed())] {
        let kept = SmartCleanup.unique(ordering)
        #expect(kept.count == 1 && kept.first?.id == item.id)
        #expect(kept.first?.blockedReason == "Busy" && kept.first?.leftoverID == owner.leftoverID)
    }
}

@Test func projectsAcrossOverlappingRootsAreCountedOnce() throws {
    let box = try Sandbox()
    for name in ["App", "Tools"] {
        try box.file(name + "/Package.swift")
        try box.file(name + "/.build/build.db")
    }
    let result = try JunkFinder(home: box.home).find(downloads: false, projects: [box.home, box.home.appending(path: "App")],
                                                   projectsOnly: true, now: Date(timeIntervalSinceNow: 60 * 86400))
    #expect(result.items.count == 2 && result.items.allSatisfy { $0.junk == .projects && !$0.safeForJunkSelection })
}

@Test func startupUsesOnlyProgramPathAndRemainsProtected() throws {
    let box = try Sandbox()
    let file = try box.file("Library/LaunchAgents/demo.plist")
    let plist = ["ProgramArguments": ["/Applications/Notes.app/Contents/MacOS/Notes", "private-argument"]]
    try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0).write(to: file)
    let item = try #require(box.inventory.startupItems().items.first { $0.url == file })
    #expect(item.subtitle == "Приложение • Notes.app" && item.blockedReason != nil)
}

@Test func startupToggleRechecksPlistAndLaunchdState() throws {
    let box = try Sandbox()
    let file = try box.file("Library/LaunchAgents/example.agent.plist")
    let state = box.home.appending(path: "state")
    let plist = ["Label":"example.agent", "Program":"/Applications/QA.app/Contents/MacOS/QA"]
    let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
    try data.write(to: file)
    let domain = "gui/\(getuid())"
    let control = StartupControl { args in
        if args == ["print-disabled", domain] {
            let mode = (try? String(contentsOf: state, encoding: .utf8)) ?? "enabled"
            return "disabled services = {\n\"example.agent\" => \(mode)\n}"
        }
        guard args.count == 2, ["enable","disable"].contains(args[0]), args[1] == domain + "/example.agent"
        else { throw HarborError("Unexpected launchctl call") }
        try (args[0] + "d").write(to: state, atomically: true, encoding: .utf8)
        return ""
    }
    func current() throws -> Candidate {
        try #require(box.inventory.startupItems(control: control).items.first { $0.id == file.path })
    }
    let initial = try current()
    #expect(initial.agent?.enabled == true)
    try control.toggle(initial, home: box.home)
    #expect(try current().agent?.enabled == false)
    #expect(throws: HarborError.self) { try control.toggle(initial, home: box.home) }
    try control.toggle(current(), home: box.home)
    #expect(try current().agent?.enabled == true)
    #expect(try Data(contentsOf: file) == data)
    try Data("changed".utf8).write(to: file)
    #expect(throws: HarborError.self) { try control.toggle(initial, home: box.home) }
    #expect(try String(contentsOf: state, encoding: .utf8) == "enabled")
}

@Test func startupProtectsSystemLabelsAndUnknownState() throws {
    let box = try Sandbox()
    let control = StartupControl { _ in "unexpected format" }
    #expect(throws: HarborError.self) { try control.overrides() }
    for name in ["com.apple.demo", "different", "outside", "invalid"] {
        let path = name == "outside" ? "Library/LaunchDaemons" : "Library/LaunchAgents"
        let url = try box.file(path + "/" + name + ".plist")
        let label = name == "different" ? "other" : name == "invalid" ? "bad/label" : name
        let data = try PropertyListSerialization.data(fromPropertyList: ["Label":label, "Program":"/bin/true"],
                                                       format: .binary, options: 0)
        try data.write(to: url)
        #expect(control.agent(url, home: box.home, overrides: [:]) == nil)
    }
}
