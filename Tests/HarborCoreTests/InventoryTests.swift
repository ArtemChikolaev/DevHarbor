import Foundation
import Testing
@testable import HarborCore

private struct RejectedMove: Recycling {
    func identity(_ url: URL) throws -> Identity { try Trash().identity(url) }
    func move(_ source: URL, expected: Identity) throws -> URL {
        Issue.record("An excluded object reached the trash adapter.")
        throw HarborError("Unexpected move")
    }
    func restore(_ receipt: Receipt) throws { Issue.record("Unexpected restore") }
}

final class Sandbox {
    let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
    var apps: URL { home.appending(path: "Applications") }
    var inventory: Inventory { Inventory(home: home, roots: [apps]) }

    init() throws { try directory(apps) }
    deinit { try? FileManager.default.removeItem(at: home) }

    func directory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    @discardableResult func file(_ path: String, size: Int = 8192) throws -> URL {
        let url = home.appending(path: path)
        try directory(url.deletingLastPathComponent())
        try Data(repeating: 71, count: size).write(to: url)
        return url
    }

    @discardableResult func bundle(_ name: String, id: String = "example.notes") throws -> URL {
        let url = apps.appending(path: name + ".app")
        try directory(url.appending(path: "Contents"))
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id], format: .xml, options: 0)
            .write(to: url.appending(path: "Contents/Info.plist"))
        return url
    }
}

@Test func diskUsesAllocatedSpaceAndDoesNotFollowLinks() throws {
    let box = try Sandbox()
    let file = try box.file("root/sub/file", size: 32768)
    try FileManager.default.linkItem(at: file, to: box.home.appending(path: "root/sub/hard"))
    try FileManager.default.createSymbolicLink(at: box.home.appending(path: "root/loop"), withDestinationURL: box.home)
    let hidden = try box.file("root/.hidden")
    var original = stat()
    var other = stat()
    #expect(lstat(file.path, &original) == 0)
    #expect(lstat(hidden.path, &other) == 0)
    let scan = try DiskScanner().measure(box.home.appending(path: "root"))
    #expect(scan.bytes == (original.st_blocks + other.st_blocks) * 512)
    #expect(scan.children.map(\.url.lastPathComponent) == ["sub", ".hidden"])
    #expect(scan.largest.count == 2)
    #expect(scan.skipped == 0)
}

@Test func limitsLargestFilesAndRejectsMissingRoot() throws {
    let box = try Sandbox()
    let disk = DiskScanner()
    for i in 1...54 { try box.file("data/\(i)", size: 4096 * i) }
    let scan = try disk.measure(box.home.appending(path: "data"))
    #expect(scan.largest.count == 50)
    #expect(scan.largest.first?.url.lastPathComponent == "54")
    #expect(scan.children.count == 54)
    #expect(throws: HarborError.self) { try disk.measure(box.home.appending(path: "missing")) }
}

@Test func excludesAppleSelfMalformedAndNestedApps() throws {
    let box = try Sandbox()
    try box.bundle("Notes")
    try box.bundle("Notes.app/Contents/Helper")
    for (number, id) in ["com.apple.Safari", "COM.Apple.Mail", "com.artemchikolaev.DevHarbor",
                         "../foo", "a..b", "id/../../Documents", "invalid"].enumerated() {
        try box.bundle(String(number), id: id)
    }
    let names = try box.inventory.applications().map(\.name)
    #expect(names == ["Notes"])
}

@Test func relatedFilesHaveSeparateConfidenceAndDuplicateProtection() async throws {
    let box = try Sandbox()
    let app = try box.inventory.application(at: box.bundle("Notes"))
    try box.file("Library/Caches/example.notes/data")
    try box.file("Library/Application Support/Notes/file")
    try box.file("Library/Preferences/example.notes.plist")
    try box.file("Library/Caches/example.notes.other/file")
    try box.file("Library/Group Containers/example.notes/file")
    let matches = try box.inventory.related(to: app, sharedID: false).items
    #expect(matches.count == 4)
    #expect(matches.filter { $0.risk == .possible }.count == 1)
    #expect(matches.first?.url == app.url)
    #expect(try box.inventory.related(to: app, sharedID: true).items.count == 1)
    try box.bundle("Other")
    let result = await Cleanup(trash: RejectedMove(), inventory: box.inventory).perform(matches, app: app)
    #expect(result.receipts.isEmpty)
    #expect(result.failures.count == 1)
}

@Test func refusesRunningApp() async throws {
    let box = try Sandbox()
    let app = try box.inventory.application(at: box.bundle("Notes"))
    let matches = try box.inventory.related(to: app, sharedID: false).items
    let result = await Cleanup(trash: RejectedMove(), inventory: box.inventory).perform(matches, app: app, isRunning: { _ in true })
    #expect(result.failures.count == 1)
    #expect(FileManager.default.fileExists(atPath: app.url.path))
}

@Test func limitsCachesAndSkipsSymlinks() throws {
    let box = try Sandbox()
    try box.file(".npm/_cacache/data")
    try box.file(".npm/credentials")
    try box.file("Library/Developer/Xcode/Archives/test")
    try box.file("Library/Developer/Xcode/iOS DeviceSupport/17.0 (21A)/Symbols")
    try box.file("Documents/secret")
    try box.directory(box.home.appending(path: "Library/Caches"))
    try FileManager.default.createSymbolicLink(at: box.home.appending(path: "Library/Caches/pip"),
                                              withDestinationURL: box.home.appending(path: "Documents"))
    let result = try box.inventory.caches()
    #expect(result.items.count == 2)
    #expect(result.items.contains { $0.xcodeKind == .support })
    #expect(result.items.filter { $0.risk == .cache }.first?.url?.lastPathComponent == "_cacache")
    #expect(result.notes.count == 1)
}

@Test func replacementAfterScanIsRejected() throws {
    let box = try Sandbox()
    let file = try box.file("old")
    let key = try Trash().identity(file)
    try FileManager.default.moveItem(at: file, to: box.home.appending(path: "new"))
    try box.file("old")
    #expect(throws: HarborError.self) { try Trash().move(file, expected: key) }
}

@Test func journalRoundTripAndRestoreWithoutOverwrite() throws {
    let box = try Sandbox()
    let trash = Trash(home: box.home)
    let staged = try box.file(".Trash/recycled")
    let target = try box.file("Library/Caches/original")
    let record = Receipt(id: UUID(), date: Date(), title: "Test", bytes: 42, original: target, trashed: staged,
                         identity: try Trash().identity(staged))
    let journal = Journal(directory: box.home)
    try journal.save([record])
    let loaded = try #require(journal.load().first)
    #expect(record.id == loaded.id)
    #expect(throws: HarborError.self) { try trash.restore(loaded) }
    try FileManager.default.removeItem(at: target)
    try trash.restore(loaded)
    #expect(try Trash().identity(target) == record.identity)
    #expect(throws: HarborError.self) { try trash.restore(loaded) }
}

@Test func journalCannotMoveUnrelatedFile() throws {
    let box = try Sandbox()
    let unrelated = try box.file("Documents/document")
    let target = box.home.appending(path: "Applications/copied")
    let entry = Receipt(id: UUID(), date: Date(), title: "Test", bytes: nil, original: target, trashed: unrelated,
                        identity: try Trash().identity(unrelated))
    #expect(throws: HarborError.self) { try Trash(home: box.home).restore(entry) }
    #expect(FileManager.default.fileExists(atPath: unrelated.path))
}

@Test func restoresPackageManagerCacheOutsideLibrary() throws {
    let box = try Sandbox()
    let staged = try box.file(".Trash/npm-cache")
    try box.directory(box.home.appending(path: ".npm"))
    let target = box.home.appending(path: ".npm/_cacache")
    let entry = Receipt(id: UUID(), date: Date(), title: "Test", bytes: nil, original: target, trashed: staged,
                        identity: try Trash().identity(staged))
    try Trash(home: box.home).restore(entry)
    #expect(FileManager.default.fileExists(atPath: target.path))
}

@Test func systemMoveFailurePreservesRelatedFiles() async throws {
    let box = try Sandbox()
    let app = try box.inventory.application(at: box.bundle("Demo"))
    let data = try box.file("Library/Caches/example.notes/file")
    let items = try box.inventory.related(to: app, sharedID: false).items
    #expect(items.count == 2)
    let result = await Cleanup(trash: RejectedMove(), inventory: box.inventory).perform(
        items, app: app, systemMove: { url, _ in
            #expect(url == app.url)
            throw CocoaError(.fileWriteNoPermission)
        })
    #expect(result.receipts.isEmpty && result.failures.count == 1)
    #expect(result.failures.first?.contains(CocoaError(.fileWriteNoPermission).localizedDescription) == true)
    #expect(FileManager.default.fileExists(atPath: data.path))
}

@Test func onlyLaunchItemsPointingInsideTheBundleAreRecognized() async throws {
    let box = try Sandbox()
    let app = try box.inventory.application(at: box.bundle("Demo"))
    let base = "Library/LaunchAgents/"
    let program = app.url.path + "/Contents/MacOS/Worker"
    for (index, path) in [program, program + "/../../../../Outside", "/bin/sh", program + "/../Bad"].enumerated() {
        let file = try box.file(base + "worker\(index).plist")
        try PropertyListSerialization.data(fromPropertyList: ["ProgramArguments": [path, program]],
                                            format: .xml, options: 0).write(to: file)
    }
    let items = try box.inventory.related(to: app, sharedID: false).items
    let matches = items.filter { $0.risk == .service }
    #expect(matches.map(\.title) == ["worker0.plist"])
    let result = await Cleanup(trash: RejectedMove(), inventory: box.inventory).perform(matches, app: app)
    #expect(result.receipts.isEmpty && result.failures.count == 1)
}

@Test func movedApplicationCanBeFollowedByVerifiedService() async throws {
    let box = try Sandbox()
    let app = try box.inventory.application(at: box.bundle("Demo"))
    let file = try box.file("Library/LaunchAgents/demo.plist")
    let program = app.url.appending(path: "Contents/Worker").path
    try PropertyListSerialization.data(fromPropertyList: ["Program": program], format: .xml, options: 0).write(to: file)
    let items = try box.inventory.related(to: app, sharedID: false).items
    #expect(items.map(\.risk) == [.data, .service])
    let output = await Cleanup(inventory: box.inventory).perform(items, app: app, systemMove: { [home = box.home] source, expected in
        let actual = try Trash().identity(source)
        #expect(expected == actual)
        let target = home.appending(component: UUID().uuidString)
        try FileManager.default.moveItem(at: source, to: target)
        return target
    })
    #expect(output.failures.isEmpty)
    #expect(output.receipts.count == 2)
}

@Test func apfsClonesCountOnceButIndependentFilesAndModifiedCopiesRemain() throws {
    let box = try Sandbox()
    let root = box.home.appending(path: "clones")
    let original = try box.file("clones/a/original", size: 131072)
    let other = try box.file("clones/b/independent", size: 131072)
    let copy = root.appending(path: "b/copy")
    let another = root.appending(path: "a/another")
    guard clonefile(original.path, copy.path, 0) == 0 else {
        if errno != ENOTSUP { Issue.record("clonefile failed: \(errno)") }
        return
    }
    try #require(clonefile(copy.path, another.path, 0) == 0)
    try FileManager.default.linkItem(at: original, to: root.appending(path: "a/hardlink"))
    let disk = DiskScanner()
    let first = try disk.measure(root)
    let expected = try disk.size(original).bytes + disk.size(other).bytes
    #expect(first.bytes == expected)
    #expect(first.children.reduce(0) { $0 + $1.bytes } == expected)
    #expect(first.duplicateClones == 2 && first.largest.count == 2)
    #expect(try disk.measure(root.appending(path: "b")).bytes == expected)
    try Data(repeating: 7, count: 65536).write(to: another)
    let modified = try disk.measure(root)
    let updated = try disk.size(another).bytes
    #expect(modified.bytes == expected + updated)
    #expect(modified.duplicateClones == 1 && modified.largest.count == 3)
}

@Test func dockerDiskAndUpdaterAreProtectedAcrossEntryPoints() async throws {
    let box = try Sandbox()
    let app = try box.inventory.application(at: box.bundle("Docker", id: "com.docker.docker"))
    try box.file("Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw")
    try box.file("Library/Caches/com.docker.docker.ShipIt/updates/state")
    try box.file("Library/Caches/pip/nested/Docker.raw")
    let matches = try box.inventory.related(to: app, sharedID: false).items
    #expect(matches.count == 3)
    #expect(matches.dropFirst().allSatisfy { $0.blockedReason != nil })
    let caches = try box.inventory.caches().items
    #expect(caches.first?.blockedReason != nil)
    let junk = try JunkFinder(home: box.home, temporary: []).find(downloads: false, project: nil)
    #expect(!junk.items.contains { $0.blockedReason == nil })
}

@Test func deepHiddenCopyPreventsDataRemovalEvenAfterSelection() async throws {
    let box = try Sandbox()
    let app = try box.inventory.application(at: box.bundle("Notes"))
    try box.file("Library/Preferences/example.notes.plist")
    let selection = try box.inventory.related(to: app, sharedID: false).items
    try box.bundle("one/two/three/.hidden/Other")
    #expect(try box.inventory.related(to: app, sharedID: false).items.count == 1)
    let result = await Cleanup(trash: RejectedMove(), inventory: box.inventory).perform(selection, app: app)
    #expect(result.receipts.isEmpty && result.failures.count == 1)
}

@Test func derivedDataRequiresKnownContentsOnBothPagesAtAnyAge() throws {
    let box = try Sandbox()
    let base = "Library/Developer/Xcode/DerivedData/"
    try box.file(base + "Unknown/notes.txt")
    try box.file(base + "Mixed/SourcePackages/local")
    try box.file(base + "ModuleCache.noindex/SourcePackages/local")
    try box.file(base + "SDKStatCaches.noindex/file")
    let junk = try JunkFinder(home: box.home, temporary: []).find(downloads: false, project: nil,
                                                                 now: Date(timeIntervalSinceNow: 120 * 86400))
    #expect(junk.items.filter(\.safeForJunkSelection).map(\.title) == ["SDKStatCaches.noindex"])
    let caches = try box.inventory.caches()
    #expect(caches.items.filter { $0.risk == .cache }.map(\.title) == ["SDKStatCaches.noindex"])
}

@Test func registeredCopyOutsideRootsBlocksSharedItemsButNotTheBundle() throws {
    let box = try Sandbox()
    let main = try box.bundle("Main")
    let duplicate = try box.bundle("Duplicate")
    let other = box.home.appending(path: "External.app")
    try FileManager.default.moveItem(at: duplicate, to: other)
    let inv = Inventory(home: box.home, roots: [box.apps], registeredApps: { _ in [main, other] })
    try box.file("Library/Preferences/example.notes.plist")
    let app = try inv.application(at: main)
    #expect(try inv.related(to: app, sharedID: false).items.map(\.id) == [main.path])
    try FileManager.default.removeItem(at: other)
    #expect(try inv.related(to: app, sharedID: false).items.count == 2)
}

@Test func appPresetDoesNotIncludeContainersDatabasesOrNamedMatches() throws {
    let box = try Sandbox()
    let app = try box.inventory.application(at: box.bundle("Notes"))
    for path in ["Library/Preferences/example.notes.plist", "Library/Caches/example.notes/Cache.db",
                 "Library/Logs/example.notes/test.log", "Library/Application Support/Notes/file",
                 "Library/Application Support/example.notes/important.db",
                 "Library/Containers/example.notes/Data/Documents/personal",
                 "Library/HTTPStorages/example.notes/db"] { try box.file(path) }
    let items = try box.inventory.related(to: app, sharedID: false).items
    #expect(items.count == 8)
    #expect(Set(items.filter(\.includeWithApp).map(\.title)) == ["Notes.app", "Настройки", "Журналы", "Кэш"])
}

@Test func newlyAppearedDockerDiskBlocksWholeUninstallAndDataOnly() async throws {
    let box = try Sandbox()
    let app = try box.inventory.application(at: box.bundle("Docker", id: "com.docker.docker"))
    let file = try box.file("Library/Containers/com.docker.docker/Data/temporary")
    let items = try box.inventory.related(to: app, sharedID: false).items
    try #require(items.count == 2 && items.allSatisfy { $0.blockedReason == nil })
    try FileManager.default.moveItem(at: file, to: file.deletingLastPathComponent().appending(path: "Docker.raw"))
    let cleanup = Cleanup(trash: RejectedMove(), inventory: box.inventory)
    for selected in [items, Array(items.dropFirst())] {
        let result = await cleanup.perform(selected, app: app)
        #expect(result.receipts.isEmpty && result.failures.count == 1)
    }
}

@Test func mixedDerivedDataOffersOnlyBuildAndIndexOnBothPages() throws {
    let box = try Sandbox()
    let base = "Library/Developer/Xcode/DerivedData/App-abcdefghijklmnopqrstuvwxyzab/"
    let junk = JunkFinder(home: box.home, temporary: [])
    try box.file(base + "Build/result")
    let original = try #require(box.inventory.caches().items.first)
    try box.file(base + "SourcePackages/repo/.git/HEAD")
    try box.file(base + "Index.noindex/file")
    try box.file(base + "notes.txt")
    let caches = try box.inventory.caches().items
    let matches = try junk.find(downloads: false, project: nil).items
    #expect(Set(caches.map(\.id)) == Set(matches.map(\.id)))
    #expect(Set(caches.compactMap { $0.url?.lastPathComponent }) == ["Build", "Index.noindex"])
    #expect(matches.allSatisfy { $0.safeForJunkSelection })
    let open = try OpenFiles()
    #expect(throws: HarborError.self) { try box.inventory.checkContents(original, at: original.url!, open: open) }
    for item in caches { try box.inventory.checkContents(item, at: item.url!, open: open) }
    for item in matches { try junk.revalidate(item, open: open) }
}

@Test func unreadableSearchRootDoesNotAuthorizeSharedData() throws {
    let box = try Sandbox()
    let inaccessible = box.home.appending(path: "Unverified")
    try FileManager.default.createSymbolicLink(at: inaccessible, withDestinationURL: box.home)
    let inv = Inventory(home: box.home, roots: [box.apps, inaccessible])
    let app = try inv.application(at: box.bundle("Notes"))
    try box.file("Library/Preferences/example.notes.plist")
    let result = try inv.related(to: app, sharedID: false)
    #expect(result.items.map(\.id) == [app.id])
    #expect(!result.notes.isEmpty)
}

@Test func scannerBoundsUnreadablePathsAndKeepsAccessibleFiles() throws {
    guard getuid() != 0 else { return }
    let box = try Sandbox()
    let root = box.home.appending(path: "data")
    let readable = try box.file("data/visible")
    let folders = try (1...24).map { try box.file("data/locked-\($0)/item").deletingLastPathComponent() }
    defer { for folder in folders { chmod(folder.path, 0o700) } }
    for folder in folders { try #require(chmod(folder.path, 0) == 0) }
    let scan = try DiskScanner().measure(root)
    #expect(scan.skipped == 24 && scan.skippedPaths.count == 20)
    #expect(Set(scan.skippedPaths).isSubset(of: Set(folders.map(\.path))))
    #expect(scan.children.map(\.url.path) == [readable.path])
    let size = try DiskScanner().size(root)
    #expect(size.skippedPaths.isEmpty && size.cleanupBlock != nil)
}

@Test func scannerChecksProtectedNamesInsideUnicodePaths() throws {
    let box = try Sandbox()
    let root = box.home.appending(path: "тест")
    try box.file("тест//.GiT/config")
    try box.file("тест/диск/DOCKER.QCow2")
    let scan = try DiskScanner().size(root)
    #expect(scan.containsRepository && scan.containsDockerDisk)
}

@Test func appLaunchedDuringFinalScanBlocksTheMove() async throws {
    let box = try Sandbox()
    let app = try box.inventory.application(at: box.bundle("Example"))
    let matches = try box.inventory.related(to: app, sharedID: false).items
    let marker = box.home.appending(path: "launch")
    let result = await Cleanup(trash: RejectedMove(), inventory: box.inventory).perform(matches, app: app, isRunning: { _ in
        if FileManager.default.fileExists(atPath: marker.path) { return true }
        try? Data().write(to: marker)
        return false
    })
    #expect(result.receipts.isEmpty && result.uncertain.isEmpty)
    #expect(result.failures.first?.contains("закройте") == true)
}
