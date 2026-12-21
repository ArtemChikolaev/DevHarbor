import Foundation
import Testing
@testable import HarborCore

private struct UninstallFixture {
    let box: Sandbox
    var journal: Journal { Journal(directory: box.home.appending(path: "history")) }
    let app: URL
    let prefs: URL
    let agent: URL

    init() throws {
        let sandbox = try Sandbox()
        box = sandbox
        let bundle = try sandbox.bundle("Demo")
        app = bundle
        prefs = try sandbox.file("Library/Preferences/example.notes.plist")
        agent = try sandbox.file("Library/LaunchAgents/example.notes.plist")
        let command = bundle.appending(path: "Contents/Worker").path
        try PropertyListSerialization.data(fromPropertyList: ["Program": command], format: .xml, options: 0).write(to: agent)
        let batch = UUID()
        let folder = sandbox.home.appending(path: ".Trash")
        try sandbox.directory(folder)
        let records = try [agent, prefs, bundle].map { original in
            let source = folder.appending(component: original == prefs ? "example.notes 2.plist" : original.lastPathComponent)
            let identity = try Trash().identity(original)
            try FileManager.default.moveItem(at: original, to: source)
            return Receipt(id: UUID(), date: Date(), title: original.lastPathComponent, bytes: 42, original: original,
                           trashed: source, identity: identity, batchID: batch, batchTitle: "Demo")
        }
        try journal.save(records)
    }

    func plan() throws -> ApplicationRestore {
        let operation = try #require(HistoryOperation.group(journal.loadForRestore()).first)
        return try #require(ApplicationRestore(operation, home: box.home))
    }
}

@Test func restoresBundleThenPreferencesThenLaunchItem() throws {
    let fixture = try UninstallFixture()
    let plan = try fixture.plan()
    #expect(plan.pending.compactMap { $0.original?.path } == [fixture.app.path, fixture.prefs.path, fixture.agent.path])
    try plan.perform(journal: fixture.journal)
    let saved = try fixture.journal.load()
    #expect(saved.allSatisfy { $0.restored && $0.isBackInPlace })
    #expect(try fixture.plan().pending.isEmpty)
}

@Test func conflictingPreferenceStopsEntireRestoreBeforeFirstMove() throws {
    let fixture = try UninstallFixture()
    let plan = try fixture.plan()
    let conflict = Data("new".utf8)
    try conflict.write(to: fixture.prefs)
    #expect(throws: HarborError.self) { try plan.perform(journal: fixture.journal) }
    #expect(!FileManager.default.fileExists(atPath: fixture.app.path))
    #expect(try Data(contentsOf: fixture.prefs) == conflict)
    #expect(try fixture.journal.load().allSatisfy { !$0.restored })
}

@Test func changedServiceIsRejectedBeforeReturningOtherFiles() throws {
    let fixture = try UninstallFixture()
    let plan = try fixture.plan()
    let file = try #require(plan.pending.last?.trashed)
    try PropertyListSerialization.data(fromPropertyList: ["Program": "/bin/false"], format: .xml, options: 0).write(to: file)
    #expect(throws: HarborError.self) { try plan.perform(journal: fixture.journal) }
    #expect(!FileManager.default.fileExists(atPath: fixture.app.path))
}

@Test func recognizesFinderReturnAndRestoresRemainingFiles() throws {
    let fixture = try UninstallFixture()
    let previous = try fixture.plan()
    let source = try #require(previous.pending.first?.trashed)
    try FileManager.default.moveItem(at: source, to: fixture.app)
    #expect(throws: HarborError.self) { try previous.perform(journal: fixture.journal) }
    let remaining = try fixture.plan()
    #expect(remaining.pending.count == 2)
    try remaining.perform(journal: fixture.journal)
    #expect(try fixture.journal.load().allSatisfy { $0.restored })
}

@Test func neverRestoresEstimatedOrChangedGroupsTogether() throws {
    let fixture = try UninstallFixture()
    let plan = try fixture.plan()
    var record = try #require(plan.records.first)
    record.batchID = nil
    let estimated = try #require(HistoryOperation.group([record]).first)
    #expect(ApplicationRestore(estimated, home: fixture.box.home) == nil)
    try fixture.journal.save(Array(plan.records.dropLast()))
    #expect(throws: HarborError.self) { try plan.perform(journal: fixture.journal) }
    #expect(!FileManager.default.fileExists(atPath: fixture.app.path))
}

@Test func launchAgentRequiresValidatedApplicationRestore() throws {
    let fixture = try UninstallFixture()
    let plan = try fixture.plan()
    let agent = try #require(plan.pending.first { $0.isLaunchItem })
    let trash = Trash(home: fixture.box.home)
    #expect(throws: HarborError.self) { try trash.restore(agent) }
    #expect(!FileManager.default.fileExists(atPath: fixture.agent.path))
    try plan.perform(journal: fixture.journal)
    #expect(agent.isBackInPlace)
}

@Test func duplicatedReceiptCannotReplaceMissingComponentAfterPreview() throws {
    let fixture = try UninstallFixture()
    let plan = try fixture.plan()
    var modified = plan.records
    modified[1] = modified[0]
    try fixture.journal.save(modified)
    #expect(throws: HarborError.self) { try plan.perform(journal: fixture.journal) }
    #expect(plan.records.allSatisfy { !$0.isBackInPlace })
}
