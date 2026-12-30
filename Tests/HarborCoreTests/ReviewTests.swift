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

@Test func toolsLimitScopeAndRecheckSdkLockBeforeMoving() async throws {
    let box = try Sandbox()
    for path in [".dartServer/.analysis-driver/00/item", ".dartServer/.prompts/file", ".pub-cache/git/pkg/.git/config",
                 ".pub-cache/bin/fvm", ".pub-cache/global_packages/package", ".pub-cache/hosted/pub.dev/pkg/file",
                 ".pub-cache/hosted/private/file", "go/pkg/mod/github.com/pkg/file", ".gradle/wrapper/dists/gradle-8.9-bin/file",
                 "fvm/versions/3.38.10/bin/flutter", "fvm/versions/3.38.10/bin/cache/artifacts/engine/sample",
                 "fvm/versions/3.38.10/bin/cache/dart-sdk/data", "fvm/versions/other/bin/flutter",
                 "fvm/versions/other/bin/cache/artifacts/engine/sample", "development/flutter/bin/cache/artifacts/engine/file"] {
        try box.file(path)
    }
    let items = try box.inventory.tools().items
    #expect(items.count == 5)
    let safe = items.filter { $0.risk == .cache }
    #expect(Set(safe.map(\.id)) == Set([".dartServer/.analysis-driver", "fvm/versions/3.38.10/bin/cache/artifacts"].map {
        box.home.appending(path: $0).path
    }))
    #expect(items.allSatisfy { box.inventory.isCache($0.url!) && $0.blockedReason == nil })
    let sdk = try #require(safe.first { $0.id.hasSuffix("artifacts") })
    let lock = try box.file("fvm/versions/3.38.10/bin/cache/lockfile")
    let handle = try FileHandle(forReadingFrom: lock)
    let out = await Cleanup(trash: StagedTrash(box: box.home), inventory: box.inventory).perform([sdk])
    #expect(out.receipts.isEmpty && out.failures.count == 1)
    try handle.close()
    let staging = box.home.appending(path: ".Trash")
    try box.directory(staging)
    let done = await Cleanup(trash: StagedTrash(box: staging), inventory: box.inventory).perform(items)
    #expect(done.receipts.count == 5 && done.failures.isEmpty)
    for receipt in done.receipts {
        try Trash(home: box.home).restore(receipt)
        #expect(FileManager.default.fileExists(atPath: receipt.original!.path))
    }
    for path in [".pub-cache", ".pub-cache/git", "fvm/versions/3.38.10", "fvm/versions/other/bin/cache/artifacts"] {
        #expect(!box.inventory.isCache(box.home.appending(path: path)))
    }
}

@Test func toolsSplitCppIndexesAndIgnoreSymlinks() throws {
    let box = try Sandbox()
    let base = "Library/Caches/vscode-cpptools/"
    let names = ["a","b","c","d"].map { String(repeating: $0, count: 32) }
    for name in names.prefix(3) { try box.file(base + name + "/.browse.VC.db") }
    try box.file(base + names[2] + "/important")
    try FileManager.default.createSymbolicLink(at: box.home.appending(path: base + names[3]), withDestinationURL: box.home)
    let open = try FileHandle(forReadingFrom: box.home.appending(path: base + names[1] + "/.browse.VC.db"))
    defer { try? open.close() }
    let items = try box.inventory.tools().items
    #expect(items.count == 3)
    let free = items.filter { $0.blockedReason == nil }
    #expect(free.map { $0.url!.lastPathComponent } == [names[0]])
    #expect(try JunkFinder(home: box.home, temporary: []).find(downloads: false, project: nil).items.isEmpty)
}

@Test func leftoverRequiresCurrentHistoryAndAbsentOwnerBeforeMoving() async throws {
    let box = try Sandbox()
    let file = try box.file("Library/Preferences/example.notes.plist")
    let journal = Journal(directory: box.home)
    try journal.prepare()
    let staging = box.home.appending(path: ".Trash")
    try box.directory(staging)
    let receipt = Receipt(id: UUID(), date: Date(), title: "Test", bytes: 42, original: box.apps.appending(path: "Test.app"),
                          trashed: staging.appending(path: "Test.app"), identity: nil, batchID: UUID(), bundleID: "example.notes")
    let item = try #require(box.inventory.leftovers([receipt]).items.first)
    #expect(item.leftoverID == "example.notes" && !item.safeForJunkSelection)
    let cleanup = Cleanup(trash: StagedTrash(box: staging), inventory: box.inventory, journal: journal)
    #expect(await cleanup.perform([item]).completedIDs.isEmpty)
    try journal.save([receipt])
    let copy = try box.bundle("Reinstalled")
    #expect(await cleanup.perform([item]).completedIDs.isEmpty)
    try FileManager.default.removeItem(at: copy)
    #expect(FileManager.default.fileExists(atPath: file.path))
    let result = await cleanup.perform([item])
    #expect(result.completedIDs == [item.id] && result.receipts.count == 1)
    #expect(!FileManager.default.fileExists(atPath: file.path))
}

@Test func changedBundleWithSameAllocationStopsEntireUninstall() async throws {
    let box = try Sandbox()
    let app = try box.inventory.application(at: box.bundle("Audit"))
    let file = try box.file("Applications/Audit.app/Contents/Resources/item", size: 1024)
    let cache = try box.file("Library/Caches/example.notes/Cache.db")
    let items = try box.inventory.related(to: app, sharedID: false).items
    try #require(items.count == 2 && items.allSatisfy { $0.blockedReason == nil })
    try Data(repeating: 88, count: 1100).write(to: file)
    #expect(try DiskScanner().size(app.url).bytes == items.first?.bytes)
    let outcome = await Cleanup(trash: StagedTrash(box: box.home), inventory: box.inventory).perform(items, app: app)
    #expect(outcome.receipts.isEmpty && outcome.failures.count == 1)
    #expect(FileManager.default.fileExists(atPath: file.path))
    #expect(FileManager.default.fileExists(atPath: cache.path))
}

@Test func changedNestedCacheWithSameTimestampIsRejectedAcrossScans() throws {
    let box = try Sandbox()
    let child = try box.file("Library/Caches/pip/sub/item")
    let finder = JunkFinder(home: box.home, temporary: [])
    let junk = try #require(finder.find(downloads: false, project: nil).items.first)
    let cache = try #require(box.inventory.caches().items.first)
    let open = try OpenFiles()
    try finder.revalidate(junk, open: open)
    try box.inventory.checkContents(cache, at: #require(cache.url), open: open)
    let original = try child.resourceValues(forKeys: [.contentModificationDateKey])
    try Data(repeating: 2, count: 8192).write(to: child)
    try FileManager.default.setAttributes([.modificationDate: try #require(original.contentModificationDate)], ofItemAtPath: child.path)
    #expect(throws: HarborError.self) { try finder.revalidate(junk, open: open) }
    #expect(throws: HarborError.self) { try box.inventory.checkContents(cache, at: child.deletingLastPathComponent().deletingLastPathComponent(), open: open) }
}

@Test func uninstallDistinguishesEmptyProfileFoldersFromData() async throws {
    let box = try Sandbox()
    let app = try box.inventory.application(at: box.bundle("Steam", id: "com.valvesoftware.steam"))
    let cache = box.home.appending(path: "Library/Caches/Steam")
    let profile = cache.appending(path: "config/htmlcache/Default")
    try box.directory(profile)
    func component() throws -> Candidate {
        try #require(box.inventory.related(to: app, sharedID: false).items.first { $0.id == cache.path })
    }
    let empty = try component()
    #expect(empty.blockedReason == nil && !empty.includeWithApp)
    #expect(CachePolicy.protection(cache) == "Профиль")
    let file = try box.file("Library/Caches/Steam/config/htmlcache/Default/Cookies", size: 0)
    #expect(try component().blockedReason == "Профиль")
    let staging = box.home.appending(path: ".Trash")
    try box.directory(staging)
    let cleanup = Cleanup(trash: StagedTrash(box: staging), inventory: box.inventory)
    let stale = await cleanup.perform([empty], app: app)
    #expect(stale.receipts.isEmpty && !stale.failures.isEmpty)
    try FileManager.default.removeItem(at: file)
    try FileManager.default.createSymbolicLink(at: file, withDestinationURL: box.home)
    #expect(try component().blockedReason == "Профиль")
    try FileManager.default.removeItem(at: file)
    let refreshed = try box.inventory.related(to: app, sharedID: false).items
    let removed = await cleanup.perform(refreshed, app: app)
    #expect(removed.receipts.count == 2 && removed.failures.isEmpty)
}

@Test func uninstallRechecksBusySupportFolderBeforeMovingApp() async throws {
    let box = try Sandbox()
    let app = try box.inventory.application(at: box.bundle("Steam", id: "com.valvesoftware.steam"))
    let file = try box.file("Library/Application Support/Steam/bin/ipcserver")
    let available = try box.inventory.related(to: app, sharedID: false).items
    let handle = try FileHandle(forReadingFrom: file)
    let busy = try box.inventory.related(to: app, sharedID: false).items
    #expect(busy.last?.blockedReason == "Используется")
    #expect(busy.last?.openComponentName == "ipcserver")
    let staging = box.home.appending(path: ".Trash")
    try box.directory(staging)
    let removed = await Cleanup(trash: StagedTrash(box: staging), inventory: box.inventory).perform(available, app: app)
    #expect(removed.receipts.isEmpty && !removed.failures.isEmpty)
    try handle.close()
    #expect(try box.inventory.related(to: app, sharedID: false).items.last?.blockedReason == nil)
}

@Test func steamUninstallAllowsOnlyRegenerableCacheContents() async throws {
    let box = try Sandbox()
    let app = try box.inventory.application(at: box.bundle("Steam", id: "com.valvesoftware.steam"))
    let cache = box.home.appending(path: "Library/Caches/Steam")
    let profile = "Library/Caches/Steam/config/htmlcache/Default"
    let entry = try box.file(profile + "/Cache/Cache_Data/index-dir/item")
    _ = try box.file(profile + "/Code Cache/js/item")
    func component() throws -> Candidate {
        try #require(box.inventory.related(to: app, sharedID: false).items.first { $0.id == cache.path })
    }

    let available = try component()
    #expect(available.blockedReason == nil && available.includeWithApp)
    #expect(CachePolicy.protection(cache) == "Профиль")
    let handle = try FileHandle(forReadingFrom: entry)
    #expect(try component().blockedReason == "Используется")
    try handle.close()
    let link = entry.deletingLastPathComponent().appending(component: "link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: box.home)
    #expect(try component().blockedReason == "Профиль")
    try FileManager.default.removeItem(at: link)
    let before = try box.inventory.related(to: app, sharedID: false).items
    let cookie = try box.file(profile + "/Cookies", size: 0)
    #expect(try component().blockedReason == "Профиль")
    let staging = box.home.appending(path: ".Trash")
    try box.directory(staging)
    let cleanup = Cleanup(trash: StagedTrash(box: staging), inventory: box.inventory)
    let stale = await cleanup.perform(before, app: app)
    #expect(stale.receipts.isEmpty && !stale.failures.isEmpty)
    try FileManager.default.removeItem(at: cookie)
    let items = try box.inventory.related(to: app, sharedID: false).items
    let result = await cleanup.perform(items, app: app)
    #expect(result.receipts.count == 2 && result.failures.isEmpty)
}

@Test func uninstallPresetRecognizesNamedWebAndBundleNetworkCaches() async throws {
    let box = try Sandbox()
    let app = try box.inventory.application(at: box.bundle("Example", id: "org.example.browser"))
    let web = "Library/Caches/Example"
    let http = "Library/Caches/org.example.browser"
    for profile in ["Default", "Profile 1", "Profile 2"] {
        try box.file("\(web)/User Data/\(profile)/Cache/Cache_Data/index")
        try box.file("\(web)/User Data/\(profile)/Code Cache/js/script")
    }
    for path in ["\(web)/EaselImagesCache", "\(web)/User Data/Profile 3", "\(http)/io.sentry"] {
        try box.directory(box.home.appending(path: path))
    }
    for path in ["Cache.db", "Cache.db-wal", "Cache.db-shm", "async.log", "fsCachedData/item"] {
        try box.file("\(http)/\(path)")
    }
    let preference = try box.file("Library/Preferences/org.example.browser.plist")
    let support = try box.file("Library/Application Support/Example/User Data/Default/Bookmarks")
    let storage = try box.file("Library/WebKit/org.example.browser/LocalStorage/item")
    let named = box.home.appending(path: web)
    let byID = box.home.appending(path: http)
    func preset() throws -> [Candidate] {
        try box.inventory.related(to: app, sharedID: false).items.filter(\.includeWithApp)
    }
    let items = try preset()
    #expect(Set(items.map(\.id)) == [app.id, named.path, byID.path, preference.path])
    #expect(items.first { $0.id == named.path }?.risk == .possible)
    #expect(CachePolicy.protection(named) == "Профиль")
    #expect(CachePolicy.application(byID) == .review)

    let staging = box.home.appending(path: ".Trash")
    try box.directory(staging)
    let cleanup = Cleanup(trash: StagedTrash(box: staging), inventory: box.inventory)
    for path in ["\(web)/User Data/Profile 2/Cookies", "\(web)/EaselImagesCache/.hidden", "\(http)/io.sentry/record"] {
        let before = try preset()
        let added = try box.file(path, size: 0)
        let changed = try box.inventory.related(to: app, sharedID: false).items
        let isWeb = path.hasPrefix(web + "/")
        let affected = try #require(changed.first { $0.id == (isWeb ? named.path : byID.path) })
        #expect(!affected.includeWithApp)
        if isWeb { #expect(affected.blockedReason == "Профиль") }
        let stale = await cleanup.perform(before, app: app)
        #expect(stale.receipts.isEmpty && !stale.failures.isEmpty)
        #expect(FileManager.default.fileExists(atPath: app.id))
        try FileManager.default.removeItem(at: added)
    }
    let result = await cleanup.perform(try preset(), app: app)
    #expect(result.receipts.count == 4 && result.failures.isEmpty)
    #expect(FileManager.default.fileExists(atPath: support.path))
    #expect(FileManager.default.fileExists(atPath: storage.path))
}

@Test func uninstallRestoreAndUninstallAgainRevalidatesAllComponents() async throws {
    let box = try Sandbox()
    let bundle = try box.bundle("Repeat", id: "org.example.repeat")
    let support = try box.file("Library/Application Support/Repeat/profile")
    for path in ["Caches/Repeat/User Data/Default/Cache/Cache_Data/index", "Caches/org.example.repeat/Cache.db",
                 "Preferences/org.example.repeat.plist", "HTTPStorages/org.example.repeat/db",
                 "HTTPStorages/org.example.repeat.binarycookies", "WebKit/org.example.repeat/store"] {
        try box.file("Library/" + path)
    }
    let staging = box.home.appending(path: ".Trash")
    try box.directory(staging)
    let journal = Journal(directory: box.home.appending(path: "journal"))
    let cleanup = Cleanup(trash: StagedTrash(box: staging), inventory: box.inventory, journal: journal)
    let app = try box.inventory.application(at: bundle)
    let initial = try box.inventory.related(to: app, sharedID: false).items
    try #require(initial.count == 8)
    let first = await cleanup.perform(initial, app: app)
    try #require(first.receipts.count == 8 && first.failures.isEmpty)
    try journal.save(first.receipts)
    let operation = try #require(HistoryOperation.group(journal.loadForRestore()).first)
    let plan = try #require(ApplicationRestore(operation, home: box.home))
    try plan.perform(journal: journal)
    #expect(try journal.load().allSatisfy { $0.restored && $0.isBackInPlace })

    let restored = try box.inventory.application(at: bundle)
    let items = try box.inventory.related(to: restored, sharedID: false).items
    try #require(items.count == 8)
    let handle = try FileHandle(forReadingFrom: support)
    let denied = await cleanup.perform(items, app: restored)
    try handle.close()
    #expect(denied.receipts.isEmpty && denied.failures.first?.contains("Application Support") == true)
    var report = CleanupReport(items, title: "Test")
    report.finish(denied)
    let failed = try #require(report.rows.first { $0.state == .failed })
    #expect(failed.title == "Application Support" && failed.reason?.contains("profile") == true)
    #expect(report.rows.filter { $0.state == .skipped }.count == 7)
    let second = await cleanup.perform(items, app: restored)
    #expect(second.receipts.count == 8 && second.failures.isEmpty)
    #expect(second.receipts.first?.batchID != first.receipts.first?.batchID)
    #expect(second.completedIDs == first.completedIDs)
}

@Test func latePreferencesReplacementRollsBackWithoutOverwritingNewFiles() async throws {
    for conflict in [false, true] {
        let box = try Sandbox()
        let bundle = try box.bundle("Rollback", id: "org.example.rollback")
        let prefs = try box.file("Library/Preferences/org.example.rollback.plist")
        let app = try box.inventory.application(at: bundle)
        let items = try box.inventory.related(to: app, sharedID: false).items
        try #require(items.count == 2 && items[1].id == prefs.path)
        let original = try Trash().identity(bundle)
        let staging = box.home.appending(path: ".Trash")
        try box.directory(staging)
        let journal = Journal(directory: box.home.appending(path: "journal"))
        try journal.prepare()
        let cleanup = Cleanup(trash: Trash(home: box.home), inventory: box.inventory, journal: journal)
        let replacement = Data(repeating: 72, count: 8192)
        let outcome = await cleanup.perform(items, app: app, shouldProceed: { index in
            if index == 1 {
                do {
                    try replacement.write(to: prefs, options: .atomic)
                    if conflict { try replacement.write(to: bundle, options: .withoutOverwriting) }
                } catch { Issue.record(error) }
            }
            return true
        }, record: journal.record, systemMove: { source, expected in
            let destination = staging.appending(path: "Rollback.app")
            try FileManager.default.moveItem(at: source, to: destination)
            return destination
        })
        #expect(outcome.errors[prefs.path] != nil)
        #expect(try Data(contentsOf: prefs) == replacement)
        let record = try #require(journal.load().first)
        if conflict {
            #expect(try Data(contentsOf: bundle) == replacement)
            #expect(!record.restored && outcome.completedIDs == [app.id])
            #expect(try Trash().identity(#require(record.trashed)) == original)
        } else {
            #expect(try Trash().identity(bundle) == original)
            #expect(record.restored && outcome.receipts.isEmpty && outcome.completedIDs.isEmpty)
            #expect(outcome.restoreStates.isEmpty)
        }
    }
}

@Test func uninstallAcceptsOnlyMetadataChurnOnUnchangedPreferences() throws {
    let box = try Sandbox()
    let app = try box.inventory.application(at: box.bundle("Delayed", id: "org.example.delayed"))
    let plist = try box.file("Library/Preferences/org.example.delayed.plist")
    let preview = try box.inventory.related(to: app, sharedID: false)
    let item = try #require(preview.items.first { $0.id == plist.path })
    try #require(item.preferenceRevision != nil)
    var info = stat()
    try #require(lstat(plist.path, &info) == 0)
    let open = try OpenFiles(forUninstall: true)
    func validate() throws {
        try box.inventory.checkContents(item, at: plist, open: open, uninstall: true)
    }
    let mode = info.st_mode & 0o777
    try #require(chmod(plist.path, mode ^ 0o100) == 0)
    #expect(throws: HarborError.self) { try validate() }
    try #require(chmod(plist.path, mode) == 0)
    #expect(try DiskScanner().size(plist).revision != item.revision)
    try validate()
    #expect(throws: HarborError.self) {
        try box.inventory.checkContents(item, at: plist, open: open)
    }

    // Same inode, byte count and original mtime, but the file contents have changed.
    let handle = try FileHandle(forWritingTo: plist)
    try handle.write(contentsOf: Data([31]))
    try #require(futimens(handle.fileDescriptor, [info.st_atimespec, info.st_mtimespec]) == 0)
    try handle.close()
    #expect(throws: HarborError.self) { try validate() }
    try Data(repeating: 71, count: 8192).write(to: plist, options: .atomic)
    #expect(throws: HarborError.self) { try validate() }
}

@Test func spotlightIgnoresMissingOrUntrustedRestoreTargets() throws {
    let box = try Sandbox()
    let url = try box.bundle("Search", id: "org.example.search")
    let receipt = Receipt(id: UUID(), date: .now, title: "Search.app", bytes: 42, original: url,
                          trashed: nil, identity: try Trash().identity(url), bundleID: "org.example.search")
    // This directory is outside the actual user's Applications roots.
    #expect(receipt.restoredApplicationURL == nil)
    #expect(receipt.spotlightStatus() == .missing)
    #expect(!receipt.requestSpotlightImport())
    try FileManager.default.removeItem(at: url)
    #expect(receipt.spotlightStatus() == .missing)
}

@Test func exclusionsChangedDuringBatchStopRemainingMoves() async throws {
    let box = try Sandbox()
    let journal = Journal(directory: box.home)
    try journal.prepare()
    let staging = box.home.appending(path: ".Trash")
    try box.directory(staging)
    let items = try ["one", "two", "three"].map { name in
        let url = try box.file("Library/Caches/" + name)
        return Candidate(title: name, subtitle: "", icon: "", bytes: nil, risk: .cache,
                         operation: .trash(url, try Trash().identity(url)))
    }
    let cleanup = Cleanup(trash: StagedTrash(box: staging), journal: journal)
    let outcome = await cleanup.perform(items, record: { receipt in
        try journal.record(receipt)
        if receipt.title == "one" { try journal.saveExclusions([.item(items[1])], replacing: []) }
    })
    #expect(outcome.completedIDs == [items[0].id])
    #expect(outcome.uncertain.isEmpty)
    #expect(outcome.failures.count == 1)
    #expect(items.dropFirst().allSatisfy { FileManager.default.fileExists(atPath: $0.id) })
}

@Test func updaterLeftoversRequireManualSelectionAndFreshChecks() async throws {
    let box = try Sandbox()
    let owner = "example.notes"
    let path = "Library/Caches/\(owner).ShipIt"
    let file = try box.file(path + "/ShipItState.plist")
    try box.file(path + "/ShipIt_stderr.log")
    let journal = Journal(directory: box.home)
    let staging = box.home.appending(path: ".Trash")
    try box.directory(staging)
    let receipt = Receipt(id: UUID(), date: Date(), title: "Test", bytes: 42, original: box.apps.appending(path: "Test.app"),
                          trashed: staging.appending(path: "Test.app"), identity: nil, batchID: UUID(), bundleID: owner)
    try journal.save([receipt])
    let inventory = box.inventory
    let cleanup = Cleanup(trash: StagedTrash(box: staging), inventory: inventory, journal: journal)
    let item = try #require(inventory.leftovers([receipt]).items.first)
    #expect(item.blockedReason == nil && !item.safeForJunkSelection && !item.includeWithApp)
    #expect(CachePolicy.protection(file.deletingLastPathComponent()) == "Обновление")
    let generic = try #require(JunkFinder(home: box.home, temporary: []).find(downloads: false, project: nil).items.first)
    #expect(generic.blockedReason == "Обновление")
    for pair in [[item, generic], [generic, item]] {
        let merged = SmartCleanup.unique(pair)
        #expect(merged.count == 1 && merged.first?.leftoverID == owner)
        #expect(merged.first?.blockedReason == nil && merged.first?.safeForJunkSelection == false)
    }

    let installed = try inventory.application(at: box.bundle("Reinstalled"))
    #expect(try inventory.leftovers([receipt]).items.isEmpty)
    #expect(try inventory.related(to: installed, sharedID: false).items.first { $0.id == item.id }?.blockedReason == "Обновление")
    #expect(await cleanup.perform([item]).completedIDs.isEmpty)
    try FileManager.default.removeItem(at: installed.url)
    let handle = try FileHandle(forReadingFrom: file)
    #expect(try inventory.leftovers([receipt]).items.first?.blockedReason == "Используется")
    #expect(await cleanup.perform([item]).completedIDs.isEmpty)
    try handle.close()
    try box.file(path + "/updates/staged")
    #expect(await cleanup.perform([item]).completedIDs.isEmpty)
    let refreshed = try #require(inventory.leftovers([receipt]).items.first)
    #expect(SmartCleanup.unique([generic, refreshed]).first?.blockedReason == "Объект изменился")
    #expect(ExclusionPolicy([.file(file)]).excludes(refreshed))
    let outcome = await cleanup.perform([refreshed])
    let moved = try #require(outcome.receipts.first)
    #expect(moved.original?.path == item.id && !FileManager.default.fileExists(atPath: file.path))
    try Trash(home: box.home).restore(moved)
    #expect(FileManager.default.fileExists(atPath: file.path))
}

@Test func leftoverUpdateExceptionPreservesOtherProtections() throws {
    let box = try Sandbox()
    let receipt = Receipt(id: UUID(), date: Date(), title: "Test", bytes: 42, original: box.apps.appending(path: "Test.app"),
                          trashed: nil, identity: nil, bundleID: "example.notes")
    let root = "Library/Caches/example.notes.ShipIt/"
    try box.file(root + "ShipItState.plist")
    let link = box.home.appending(path: root + "link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: box.apps)
    #expect(try box.inventory.leftovers([receipt]).items.first?.blockedReason != nil)
    try FileManager.default.removeItem(at: link)
    try box.file(root + "Cookies")
    #expect(try box.inventory.leftovers([receipt]).items.first?.blockedReason == "Профиль")
    try box.file(root + "Clipboard/data")
    #expect(try box.inventory.leftovers([receipt]).items.first?.blockedReason == "Буфер обмена")
    try box.file(root + ".git/config")
    #expect(try box.inventory.leftovers([receipt]).items.first?.blockedReason == "Есть чужие файлы или Git")
}

@Test func spotifyUninstallSeparatesMediaCacheAndProfileAndRestoresBothWays() async throws {
    let box = try Sandbox()
    let app = try box.inventory.application(at: box.bundle("Spotify", id: "com.spotify.client"))
    let path = "Library/Caches/com.spotify.client"
    let root = box.home.appending(path: path)
    let media = try box.file(path + "/Data/ab/ab" + String(repeating: "1", count: 38) + ".file")
    let cookie = try box.file(path + "/Browser/Cookies")
    let index = try box.file(path + "/Default/Cache/Cache_Data/index")
    try box.file(path + "/Default/Code Cache/js/script")
    let staging = box.home.appending(path: ".Trash")
    try box.directory(staging)
    let journal = Journal(directory: box.home.appending(path: "journal"))
    let cleanup = Cleanup(trash: StagedTrash(box: staging), inventory: box.inventory)
    func scan() throws -> [Candidate] { try box.inventory.related(to: app, sharedID: false).items }
    let items = try scan()
    let full = try #require(items.first { $0.includesProfile })
    #expect(full.id == root.path && full.blockedReason == nil && !full.includeWithApp)
    #expect(CachePolicy.protection(root) == "Профиль")
    let preset = items.filter(\.includeWithApp)
    #expect(Set(preset.map(\.id)) == [app.id, root.appending(path: "Data").path,
                                     root.appending(path: "Default/Cache").path,
                                     root.appending(path: "Default/Code Cache").path])
    #expect(preset.dropFirst().allSatisfy { $0.risk == .cache && $0.profileRoot?.path == root.path })
    #expect(items.dropFirst().allSatisfy { ExclusionPolicy([.category(JunkKind.caches.rawValue)]).excludes($0) })
    for selection in [[full], items] {
        let rejected = await cleanup.perform(selection, app: app)
        #expect(rejected.receipts.isEmpty && !rejected.failures.isEmpty)
    }
    let handle = try FileHandle(forReadingFrom: cookie)
    let busy = await cleanup.perform(preset, app: app)
    #expect(busy.receipts.isEmpty && !busy.failures.isEmpty)
    try handle.close()
    for entire in [false, true] {
        let selected = try scan().filter { entire ? ($0.id == app.id || $0.includesProfile) : $0.includeWithApp }
        let outcome = await cleanup.perform(selected, app: app)
        try #require(outcome.failures.isEmpty && outcome.receipts.count == (entire ? 2 : 4))
        #expect(!FileManager.default.fileExists(atPath: media.path))
        #expect(!FileManager.default.fileExists(atPath: index.path))
        #expect(FileManager.default.fileExists(atPath: cookie.path) == !entire)
        try journal.save(outcome.receipts)
        let operation = try #require(HistoryOperation.group(journal.loadForRestore()).first)
        try #require(ApplicationRestore(operation, home: box.home)).perform(journal: journal)
        #expect(try journal.load().allSatisfy { $0.restored && $0.isBackInPlace })
    }
}

@Test func profileCacheRejectsUnknownFilesLinksAndChangedContents() async throws {
    let box = try Sandbox()
    let app = try box.inventory.application(at: box.bundle("Spotify", id: "com.spotify.client"))
    let root = "Library/Caches/com.spotify.client/"
    let path = root + "Data/00/" + String(repeating: "0", count: 40) + ".file"
    let file = try box.file(path)
    func scan() throws -> [Candidate] { try box.inventory.related(to: app, sharedID: false).items }
    let initial = try scan()
    try #require(initial.contains { $0.profileRoot != nil })
    let unexpected = try box.file(root + "Data/00/document", size: 0)
    #expect(try !scan().contains { $0.profileRoot != nil })
    let result = await Cleanup(trash: StagedTrash(box: box.home), inventory: box.inventory)
        .perform(initial.filter(\.includeWithApp), app: app)
    #expect(!result.failures.isEmpty && result.receipts.isEmpty)
    try FileManager.default.removeItem(at: unexpected)
    try FileManager.default.createSymbolicLink(at: unexpected, withDestinationURL: file)
    #expect(try scan().dropFirst().allSatisfy { $0.blockedReason == "Профиль" })
    try FileManager.default.removeItem(at: unexpected)
    try box.file(root + "Updates/pending")
    #expect(try scan().dropFirst().allSatisfy { $0.blockedReason == "Обновление" })
}

private struct SystemOnlyTrash: Recycling {
    let trash: Trash
    func identity(_ url: URL) throws -> Identity { try trash.identity(url) }
    func move(_ source: URL, expected: Identity) throws -> URL {
        Issue.record("Managed data must use the system mover")
        throw HarborError("Unexpected move")
    }
    func restore(_ receipt: Receipt) throws { try trash.restore(receipt) }
}

@Test func managedDataUsesSystemMoveForExactOwnerIncludingLeftovers() async throws {
    let box = try Sandbox()
    let app = try box.inventory.application(at: box.bundle("Example"))
    let paths = ["Library/Containers/example.notes", "Library/Application Scripts/example.notes"]
    for path in paths { try box.file(path + "/item") }
    let items = try box.inventory.related(to: app, sharedID: false).items
    let staging = box.home.appending(path: ".Trash")
    try box.directory(staging)
    let journal = Journal(directory: box.home.appending(path: "journal"))
    let cleanup = Cleanup(trash: SystemOnlyTrash(trash: Trash(home: box.home)), inventory: box.inventory, journal: journal)
    let managed = Set(paths.map { box.home.appending(path: $0).path })
    let systemMove: @Sendable (URL, Identity) async throws -> URL = { url, key in
        #expect(url.path == app.id || managed.contains(url.path))
        #expect(try Trash().identity(url) == key)
        let destination = staging.appending(component: UUID().uuidString)
        try FileManager.default.moveItem(at: url, to: destination)
        return destination
    }
    let first = await cleanup.perform(items.filter { $0.id == app.id || $0.id.contains("/Containers/") },
                                      app: app, systemMove: systemMove)
    try #require(first.failures.isEmpty && first.receipts.count == 2)
    try journal.save(first.receipts)
    let remaining = try box.inventory.leftovers(journal.load()).items
    try #require(remaining.count == 1 && remaining[0].title == "Сценарии")
    let last = await cleanup.perform(remaining, systemMove: systemMove)
    #expect(last.failures.isEmpty && last.receipts.count == 1)
}

@Test func refusedContainerRollsBackOnlyWithConfirmedUnmovedSource() async throws {
    for mode in ["denied", "cancelled", "timeout", "replaced"] {
        let box = try Sandbox()
        let app = try box.inventory.application(at: box.bundle("Example"))
        try box.file("Library/Containers/example.notes/Data/item")
        let items = try box.inventory.related(to: app, sharedID: false).items
        try #require(items.count == 2)
        let staging = box.home.appending(path: ".Trash")
        try box.directory(staging)
        let journal = Journal(directory: box.home.appending(path: "journal"))
        try journal.prepare()
        let cleanup = Cleanup(trash: SystemOnlyTrash(trash: Trash(home: box.home)), inventory: box.inventory)
        let outcome = await cleanup.perform(items, app: app, record: journal.record, systemMove: { source, key in
            let destination = staging.appending(component: source.lastPathComponent)
            if source.path == app.id {
                try FileManager.default.moveItem(at: source, to: destination)
                return destination
            }
            if mode == "timeout" { throw POSIXError(.ETIMEDOUT) }
            if mode == "cancelled" { throw MoveRefusal.cancelled }
            if mode == "replaced" {
                try FileManager.default.moveItem(at: source, to: destination)
                try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
            }
            throw CocoaError(.fileWriteNoPermission)
        })
        let unchanged = mode == "denied" || mode == "cancelled"
        var report = CleanupReport(items, title: "Test")
        report.finish(outcome)
        #expect(report.rows[1].state == (unchanged ? .failed : .unknown))
        #expect(outcome.receipts.isEmpty == unchanged)
        #expect(FileManager.default.fileExists(atPath: app.id) == unchanged)
        #expect(try journal.load().first?.restored == unchanged)
    }
}
