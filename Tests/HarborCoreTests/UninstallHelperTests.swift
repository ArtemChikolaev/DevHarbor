import Foundation
import Testing
@testable import HarborCore

@Test func launchAgentMustMatchTheLiveService() {
    let path = URL(filePath: "/Users/test/Library/Application Support/Steam/test.steam.worker.plist")
    let target = "user/501/test.steam.worker"
    let output = """
    user/501/test.steam.worker = {
    \tpath = \(path.path)
    \ttype = LaunchAgent
    \tstate = running
    \tprogram = /path/worker
    \tpid = 42
    }
    """
    func matches(_ text: String) -> Bool {
        UninstallHelper.matches(text, target: target, plist: path, program: "/path/worker", pid: 42)
    }
    #expect(matches(output))
    for value in ["user/501", path.path, "LaunchAgent", "running", "/path/worker", "pid = 42"] {
        #expect(!matches(output.replacingOccurrences(of: value, with: value + "X")))
    }
    #expect(!matches(output.replacingOccurrences(of: "\tpid", with: "\t\tpid")))
}

@Test func unrelatedReaderCannotBeStoppedByUninstaller() throws {
    let box = try Sandbox()
    let app = try box.inventory.application(at: box.bundle("Steam", id: "com.valvesoftware.steam"))
    let file = try box.file("Library/Application Support/Steam/data")
    let handle = try FileHandle(forReadingFrom: file)
    defer { try? handle.close() }
    let item = try #require(box.inventory.related(to: app, sharedID: false).items.last)
    #expect(item.openPIDs.contains(getpid()))
    #expect(item.openHelpers.isEmpty && item.blockedReason == "Используется")
    #expect(UninstallHelper.identify(1, app: app, home: box.home, plists: []) == nil)
}

@Test func supportAgentRequiresMatchingOwnerLabelAndProgram() throws {
    let box = try Sandbox()
    let app = try box.inventory.application(at: box.bundle("Steam", id: "com.valvesoftware.steam"))
    let worker = try box.file("Library/Application Support/Steam/steamapps/steamclean")
    let label = "com.valvesoftware.steamclean"
    let file = try box.file("Library/LaunchAgents/" + label + ".plist")
    func write(_ name: String, _ path: String) throws {
        try PropertyListSerialization.data(fromPropertyList: ["Label":name,"Program":path],
                                           format:.xml,options:0).write(to:file)
    }
    try write(label,worker.path)
    #expect(box.inventory.linkedServices(app).contains { $0.path == file.path })
    try write(label,worker.path.replacingOccurrences(of: "/Steam/", with: "/Steam Beta/"))
    #expect(!box.inventory.linkedServices(app).contains { $0.path == file.path })
    try write("another.label",worker.path)
    #expect(!box.inventory.linkedServices(app).contains { $0.path == file.path })
    try write(label, "/bin/sleep")
    #expect(!box.inventory.linkedServices(app).contains { $0.path == file.path })
}

@Test func batchStopsBundledWorkersAndLeavesUnrelatedProcessesAlone() async throws {
    let box = try Sandbox()
    let app = try box.inventory.application(at: box.bundle("BatchTest", id: "example.batch"))
    var processes: [Process] = []
    defer {
        for process in processes where process.isRunning { process.terminate() }
    }
    func start(_ relativePath: String) throws -> Process {
        let path = box.home.appending(path: relativePath)
        try box.directory(path.deletingLastPathComponent())
        try FileManager.default.copyItem(at: URL(filePath: "/bin/sleep"), to: path)
        let sign = Process()
        sign.executableURL = URL(filePath: "/usr/bin/codesign")
        sign.arguments = ["--force", "--sign", "-", path.path]
        sign.standardError = FileHandle.nullDevice
        try sign.run()
        sign.waitUntilExit()
        try #require(sign.terminationStatus == 0)
        let process = Process()
        process.executableURL = path
        process.arguments = ["60"]
        try process.run()
        processes.append(process)
        return process
    }
    let one = try start("Applications/BatchTest.app/Contents/Helpers/Worker")
    let two = try start("Applications/BatchTest.app/Contents/Helpers/Other")
    let unrelated = try start("Library/Application Support/BatchTest/Worker")
    let items = try box.inventory.related(to: app, sharedID: false).items
    let helpers = UninstallHelper.available(in: items + items, app: app, exclusions: ExclusionPolicy([]))
    try #require(helpers.map(\.id).sorted() == [one.processIdentifier, two.processIdentifier].sorted())
    #expect(items.first?.blockedReason == "Используется")
    let excluded = ExclusionPolicy([.file(app.url)])
    let protected = try await box.inventory.stopHelpers(for: app, previous: helpers, exclusions: excluded) {}
    #expect(protected.items.first?.openHelpers.count == 2)
    #expect(one.isRunning && two.isRunning)
    await #expect(throws: HarborError.self) {
        try await box.inventory.stopHelpers(for: app, previous: helpers, exclusions: ExclusionPolicy([])) {
            throw HarborError("Приложение снова запущено.")
        }
    }
    #expect(one.isRunning && two.isRunning)
    let after = try await box.inventory.stopHelpers(for: app, previous: helpers, exclusions: ExclusionPolicy([])) {}
    #expect(!one.isRunning && !two.isRunning)
    #expect(after.items.first?.blockedReason == nil && after.items.first?.openHelpers.isEmpty == true)
    #expect(unrelated.isRunning && after.items.last?.blockedReason == "Используется")
}

@Test func postExitScanReadsReplacementPreferencesAndRejectsLateChanges() async throws {
    let box = try Sandbox()
    let app = try box.inventory.application(at: box.bundle("Delayed", id: "org.example.delayed"))
    let plist = try box.file("Library/Preferences/org.example.delayed.plist")
    let original = try Trash().identity(plist)
    let exit = ContinuousClock.now.advanced(by: .milliseconds(-5500))
    let inventory = box.inventory
    async let result = inventory.inspectComponents(of: app, sharedID: false, exitedAt: exit)
    try await Task.sleep(for: .milliseconds(100))
    try Data(repeating: 72, count: 8192).write(to: plist, options: .atomic)
    let replacement = try Trash().identity(plist)
    let findings = try await result
    let item = try #require(findings.items.first { $0.id == plist.path })
    #expect(original != replacement && item.operation == .trash(plist, replacement))
    try Data(repeating: 73, count: 8192).write(to: plist, options: .atomic)
    let denied = await Cleanup(inventory: box.inventory).perform(findings.items, app: app, shouldProceed: { _ in false })
    #expect(denied.receipts.isEmpty && denied.errors[plist.path] != nil)
    #expect(FileManager.default.fileExists(atPath: app.id))
}
