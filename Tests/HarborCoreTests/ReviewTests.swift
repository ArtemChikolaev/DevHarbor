import Foundation
import Testing
@testable import HarborCore

private struct StagedTrash: Recycling {
    let box: URL
    func identity(_ url: URL) throws -> Identity { try Trash().identity(url) }
    func move(_ source: URL, expected: Identity) throws -> URL {
        let target = box.appending(component: UUID().uuidString)
        try FileManager.default.moveItem(at: source, to: target)
        return target
    }
    func restore(_ receipt: Receipt) throws { Issue.record("Unexpected restore") }
}

@Test func interruptedBatchAndDamagedHistory() async throws {
    let box = try Sandbox()
    let journal = Journal(directory: box.home)
    try journal.prepare()
    let staging = box.home.appending(path: ".Trash")
    try box.directory(staging)
    let trash = StagedTrash(box: staging)
    let items = try ["one", "two"].map { name in
        let file = try box.file("Library/Caches/" + name)
        return Candidate(title: name, subtitle: "", icon: "", bytes: nil, risk: .cache,
                         operation: .trash(file, try trash.identity(file)))
    }
    let outcome = await Cleanup(trash: trash).perform(items, shouldProceed: { $0 == 0 }, record: journal.record)
    #expect(outcome.receipts.count == 1 && outcome.failures.isEmpty)
    #expect(FileManager.default.fileExists(atPath: items[1].id))
    let reopened = Journal(directory: box.home)
    #expect(try reopened.load().map(\.title) == ["one"])
    try reopened.save(reopened.load())
    #expect(try journal.load().count == 1)
    let path = box.home.appending(path: "history.json")
    let corruption = Data("invalid".utf8)
    try corruption.write(to: path)
    #expect(throws: Error.self) { try journal.save([]) }
    #expect(try Data(contentsOf: path) == corruption)
}

@Test func relatedFilesAreRecheckedBeforeMovingBundle() async throws {
    let box = try Sandbox()
    let app = try box.inventory.application(at: box.bundle("Notes"))
    let file = try box.file("Library/Containers/example.notes/Data/Documents/Demo")
    let items = try box.inventory.related(to: app, sharedID: false).items
    #expect(items.count == 2)
    let cleanup = Cleanup(trash: StagedTrash(box: box.home), inventory: box.inventory)
    let handle = try FileHandle(forReadingFrom: file)
    let first = await cleanup.perform(items, app: app)
    try handle.close()
    #expect(first.receipts.isEmpty && first.failures.count == 1)
    try box.file("Library/Containers/example.notes/Data/Documents/New")
    let second = await cleanup.perform(items, app: app)
    #expect(second.receipts.isEmpty && second.failures.count == 1)
    #expect(FileManager.default.fileExists(atPath: app.url.path))
}

@Test func gitTrackedProjectFilesAndUnmarkedBuildDirectoriesAreProtected() throws {
    let box = try Sandbox()
    let folder = box.home.appending(path: "source")
    let output = folder.appending(path: "build")
    try box.file("source/CMakeLists.txt")
    let data = try box.file("source/build/config.txt")
    let scanner = JunkFinder(home: box.home, temporary: [])
    let now = Date(timeIntervalSinceNow: 60 * 86400)
    func scan() throws -> [Candidate] {
        try scanner.find(downloads: false, project: folder, now: now).items
    }
    #expect(try scan().isEmpty)
    try box.file("source/build/CMakeCache.txt")
    func git(_ args: [String]) throws {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/git")
        process.arguments = ["-C", folder.path] + args
        process.environment = ["PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"]
        _ = try LocalCommands.output(process)
    }
    try git(["init", "-q"])
    let match = try #require(scan().first)
    #expect(match.id == output.path)
    let staging = box.home.appending(path: ".Trash")
    try box.directory(staging)
    let moved = staging.appending(path: "build")
    let key = try Trash().identity(output)
    try FileManager.default.moveItem(at: output, to: moved)
    let receipt = Receipt(id: UUID(), date: Date(), title: "build", bytes: 42, original: output, trashed: moved, identity: key)
    try Trash(home: box.home).restore(receipt)
    #expect(FileManager.default.fileExists(atPath: data.path))
    try git(["add", "--", "build/config.txt"])
    #expect(try scan().isEmpty)
    #expect(throws: HarborError.self) { try scanner.revalidate(match, now: now) }
}

@Test func historyPreservesBatchIdentityAcrossPendingAndSavedRecords() async throws {
    let box = try Sandbox()
    let journal = Journal(directory: box.home)
    try journal.prepare()
    let trash = StagedTrash(box: box.home)
    let items = try ["Library/Logs/a.log", "Library/Caches/b", "Library/Logs/c.log"].map { name in
        let file = try box.file(name)
        return Candidate(title: name, subtitle: "", icon: "", bytes: 42, risk: .review,
                         operation: .trash(file, try trash.identity(file)))
    }
    let cleanup = Cleanup(trash: trash)
    let first = await cleanup.perform(Array(items.prefix(2)), batchTitle: "Очистка мусора", record: journal.record)
    #expect(first.receipts.count == 2)
    try journal.save(journal.load())
    let second = await cleanup.perform([items[2]], batchTitle: "Очистка мусора", record: journal.record)
    #expect(second.receipts.count == 1)
    var receipts = try journal.load()
    receipts[0].restored = true
    let groups = HistoryOperation.group(receipts)
    #expect(groups.count == 2)
    #expect(groups.allSatisfy { !$0.estimated && $0.title == "Очистка мусора" })
    #expect(groups.first?.records.first?.restored == true)
    #expect(groups.last?.bytes == 84)
}

@Test func legacyRecordsUseGapsAndNeverMergePermanentActions() throws {
    let date = Date()
    let records = (0..<5).map { offset in
        Receipt(id: UUID(), date: date.addingTimeInterval([0, -1, -12, -13, -14][offset]),
                title: "Record", bytes: 3, original: URL(filePath: "/Library/Logs/demo.log"),
                trashed: offset < 3 ? URL(filePath: "/.Trash/file") : nil, identity: nil)
    }
    let data = try JSONEncoder().encode(records)
    #expect(!String(decoding: data, as: UTF8.self).contains("batchID"))
    let groups = HistoryOperation.group(try JSONDecoder().decode([Receipt].self, from: data))
    #expect(groups.map { $0.records.count } == [2, 1, 1, 1])
    #expect(groups.first?.title == "Очистка журналов")
    #expect(groups.allSatisfy { $0.estimated })
}

@Test func legacyCacheNamedLikeAnAppIsNotAnUninstall() {
    let cached = Receipt(id: UUID(), date: Date(), title: "test.app", bytes: 42,
                         original: URL.homeDirectory.appending(path: "Library/Caches/example.app"),
                         trashed: URL(filePath: "/.Trash/example.app"), identity: nil)
    #expect(HistoryOperation.group([cached]).first?.title == "Очистка кэшей")
}
