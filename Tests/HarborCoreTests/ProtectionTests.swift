import Foundation
import Testing
@testable import HarborCore

private func candidate(_ url: URL) throws -> Candidate {
    Candidate(title: url.lastPathComponent, subtitle: "", icon: "", bytes: 42, risk: .cache,
              operation: .trash(url, try Trash().identity(url)), junk: .logs)
}

@Test func pathRulesProtectAncestorsAndDescendantsButNotSimilarNames() throws {
    let box = try Sandbox()
    let nested = try candidate(box.file("Library/Caches/Example/keep/file"))
    let parent = try candidate(box.home.appending(path: "Library/Caches/Example"))
    let unrelated = try candidate(box.file("Library/Caches/Example2/file"))
    let policy = ExclusionPolicy([.path(parent.id + "/KEEP")])
    #expect(policy.excludes(parent))
    #expect(policy.excludes(nested))
    #expect(!policy.excludes(unrelated))
    let volumeRule = ExclusionPolicy([.path("/System/Volumes/Data" + nested.id)])
    #expect(volumeRule.excludes(nested) && volumeRule.excludes(parent))
    #expect(!volumeRule.excludes(unrelated))
    #expect(ExclusionPolicy([.category(JunkKind.logs.rawValue)]).excludes(nested))
}

@Test func resourceAndApplicationRulesCoverSeparateScans() throws {
    let box = try Sandbox()
    let app = try box.inventory.application(at: box.bundle("Demo"))
    let cache = try candidate(box.file("Library/Caches/example.notes/child"))
    let logs = try candidate(box.file("Library/Logs/Demo/app.log"))
    let policy = ExclusionPolicy([.app(app, components: [logs])])
    #expect(policy.excludes(cache))
    #expect(policy.excludes(logs))
    #expect(policy.excludes(try candidate(app.url), app: app))
    let sdk = Candidate(title: "SDK", subtitle: "", icon: "", bytes: nil, risk: .permanent,
                        operation: .sdk("example"), managedPaths: [app.url])
    #expect(ExclusionPolicy([.item(sdk)]).excludes(sdk))
    #expect(ExclusionPolicy([.path(app.id + "/Contents")]).excludes(sdk))
}

@Test func unreadableRulesAreNeverSilentlyReplaced() throws {
    let box = try Sandbox()
    let journal = Journal(directory: box.home)
    let rule = Exclusion.path(box.home.path)
    try journal.saveExclusions([rule], replacing: [])
    #expect(try journal.exclusions() == [rule])
    #expect(throws: HarborError.self) { try journal.saveExclusions([], replacing: []) }
    let file = box.home.appending(path: "exclusions.json")
    try Data([0]).write(to: file)
    #expect(throws: (any Error).self) { try journal.saveExclusions([], replacing: [rule]) }
    #expect(try Data(contentsOf: file) == Data([0]))
}

@Test func excludedItemCancelsWholePlanBeforeExecution() async throws {
    let box = try Sandbox()
    let a = try candidate(box.file("Library/Logs/a"))
    let b = try candidate(box.file("Library/Logs/b"))
    let result = await Cleanup().perform([a, b], exclusions: ExclusionPolicy([.item(b)]),
                                         shouldProceed: { _ in Issue.record("Started"); return false })
    #expect(result.receipts.isEmpty && result.failures.count == 1)
    var report = CleanupReport([a, b], title: "Test")
    report.finish(result)
    #expect(!report.success && report.rows.allSatisfy { $0.state == .skipped && $0.reason != nil })
}

@Test func reportsKeepEveryOutcomeAndFullReasons() throws {
    let box = try Sandbox()
    let items = try (1...5).map { try candidate(box.file("Library/Logs/\($0)")) }
    var result = Outcome()
    result.stopped = true
    result.completedIDs.insert(items[0].id)
    result.errors[items[1].id] = String(repeating: "a", count: 2000)
    result.errors[items[2].id] = "Timeout"
    result.uncertain.insert(items[2].id)
    var report = CleanupReport(items, title: "Test")
    report.finish(result)
    let journal = Journal(directory: box.home)
    try journal.saveReport(report)
    let restored = try #require(journal.reports(history: []).first)
    #expect(!restored.success && restored.stopped && restored.trashedBytes == 42)
    #expect(restored.rows.map(\.state) == [.trash, .failed, .unknown, .skipped, .skipped])
    #expect(restored.rows[1].reason?.count == 2000)
}

@Test func interruptedReportUsesMatchingReceiptsAndClearPreservesRules() throws {
    let box = try Sandbox()
    let journal = Journal(directory: box.home)
    let items = try [candidate(box.file("Library/Logs/a")), candidate(box.file("Library/Logs/b"))]
    let report = CleanupReport(items, title: "Test")
    try journal.prepare()
    try journal.saveReport(report)
    try journal.record(Receipt(id: UUID(), date: Date(), title: "a", bytes: 42, original: items[0].url,
                               trashed: box.home.appending(path: ".Trash/a"), identity: nil, batchID: report.id))
    let partial = try #require(journal.reports(history: journal.load()).first)
    #expect(!partial.finished && !partial.success && partial.rows.map(\.state) == [.trash, .unknown])
    try journal.saveExclusions([.item(items[1])], replacing: [])
    try journal.clear()
    #expect(try journal.reports(history: []).isEmpty)
    #expect(try journal.load().isEmpty)
    #expect(try journal.exclusions().count == 1)
}

@Test func ordinaryBatchChecksAllDestinationsAndSupportsPartialReturn() throws {
    let box = try Sandbox()
    let journal = Journal(directory: box.home)
    let id = UUID()
    let records = try ["one", "two", "three"].map { name in
        let file = try box.file(".Trash/\(name)")
        return Receipt(id: UUID(), date: Date(), title: name, bytes: 42, original: box.home.appending(path: "Library/\(name)"),
                       trashed: file, identity: try Trash().identity(file), batchID: id)
    }
    try journal.save(records)
    let conflict = try box.file("Library/two", size: 2)
    let plan = try #require(FileRestore(HistoryOperation.group(records)[0], home: box.home))
    #expect(throws: HarborError.self) { try plan.perform(Set(records.map(\.id)), journal: journal) }
    #expect(try Data(contentsOf: conflict).count == 2)
    #expect(try journal.loadForRestore().allSatisfy { !$0.restored })
    try plan.perform([records[0].id, records[2].id], journal: journal)
    #expect(try journal.load().map(\.restored) == [true, false, true])
    #expect(throws: HarborError.self) { try plan.perform([records[0].id], journal: journal) }
}

@Test func leftoversRequireUnrestoredUninstallAndMissingApplication() throws {
    let box = try Sandbox()
    try box.file("Library/Preferences/example.notes.plist")
    try box.file("Library/Preferences/other.notes.plist")
    var record = Receipt(id: UUID(), date: Date(), title: "Test", bytes: 42, original: box.apps.appending(path: "Test.app"),
                         trashed: box.home.appending(path: ".Trash/Test.app"), identity: nil, batchID: UUID())
    #expect(try box.inventory.leftovers([record]).items.isEmpty)
    record.bundleID = "example.notes"
    #expect(try box.inventory.leftovers([record]).items.map(\.title) == ["Настройки"])
    record.restored = true
    #expect(try box.inventory.leftovers([record]).items.isEmpty)
    record.restored = false
    try box.bundle("Other")
    #expect(try box.inventory.leftovers([record]).items.isEmpty)
}

@Test func projectScanSkipsGlobalCaches() throws {
    let box = try Sandbox()
    try box.file("Library/Caches/example.notes/data")
    let project = box.home.appending(path: "Project")
    try box.file("Project/package.json")
    try box.file("Project/node_modules/.package-lock.json")
    let items = try JunkFinder(home: box.home).find(downloads: true, project: project, projectsOnly: true,
                                                     now: Date(timeIntervalSinceNow: 60 * 86400)).items
    #expect(items.map(\.junk) == [.projects])
}

@Test func duplicateOrNestedTargetsStopBeforeAnyMove() async throws {
    let box = try Sandbox()
    let child = try candidate(box.file("Library/Logs/Group/a"))
    let folder = try candidate(box.home.appending(path: "Library/Logs/Group"))
    for items in [[child, folder], [folder, child], [child, child]] {
        let outcome = await Cleanup().perform(items, shouldProceed: { _ in
            Issue.record("Invalid plan was started")
            return false
        })
        #expect(outcome.receipts.isEmpty && !outcome.failures.isEmpty)
    }
}

@Test func consolidatingHistoryRecoversUnwrittenReceiptAndAvoidsDuplicates() throws {
    let box = try Sandbox()
    let journal = Journal(directory: box.home)
    try journal.prepare()
    let batch = UUID()
    let rows = ["a", "b"].map {
        Receipt(id: UUID(), date: Date(), title: $0, bytes: 42, original: nil, trashed: nil, identity: nil, batchID: batch)
    }
    try journal.record(rows[0])
    try journal.consolidate(rows)
    let saved = try journal.load()
    #expect(saved.count == 2 && Set(saved.map(\.id)) == Set(rows.map(\.id)))
}

@Test func categoryProtectionFollowsSharedCachesAcrossScans() throws {
    let box = try Sandbox()
    try box.file(".gradle/wrapper/dists/gradle-8.5-bin/file")
    try box.file("Library/Caches/go-build/object")
    try box.file("Library/Developer/Xcode/DerivedData/ModuleCache.noindex/object")
    let tools = try box.inventory.tools().items
    let caches = try box.inventory.caches().items
    let smart = try JunkFinder(home: box.home, temporary: []).find(downloads: false, project: nil).items
    for (name, categories) in [
        ("gradle-8.5-bin", ["JVM и Android", "Gradle · Дистрибутивы"]),
        ("go-build", ["Go", JunkKind.packages.rawValue]),
        ("ModuleCache.noindex", ["Xcode · Derived Data", JunkKind.derived.rawValue])
    ] {
        let matches = (tools + caches + smart).filter { $0.url?.lastPathComponent == name }
        #expect(matches.count >= 2)
        for group in categories {
            let policy = ExclusionPolicy([.category(group)])
            for item in matches { #expect(policy.excludes(item), "Missing protection for \(name) via \(group) in \(item.title)") }
        }
    }
}

@Test func uninstallRespectsExcludedCacheAndLogCategories() throws {
    let box = try Sandbox()
    let app = try box.inventory.application(at: box.bundle("Notes"))
    try box.file("Library/Caches/example.notes/Cache.db")
    try box.file("Library/Logs/example.notes/test.log")
    let items = try box.inventory.related(to: app, sharedID: false).items
    let policy = ExclusionPolicy([.category(JunkKind.caches.rawValue), .category(JunkKind.logs.rawValue)])
    #expect(items.filter { !policy.excludes($0, app: app) }.map(\.id) == [app.id])
}

@Test func duplicateFileReceiptCannotStartPartialRestore() throws {
    let box = try Sandbox()
    let journal = Journal(directory: box.home)
    let id = UUID()
    try box.directory(box.home.appending(path: "Library"))
    let records = try ["one", "two"].map { name in
        let file = try box.file(".Trash/\(name)")
        return Receipt(id: UUID(), date: Date(), title: name, bytes: 42, original: box.home.appending(path: "Library/\(name)"),
                       trashed: file, identity: try Trash().identity(file), batchID: id)
    }
    let plan = try #require(FileRestore(HistoryOperation.group(records)[0], home: box.home))
    try journal.save([records[0], records[0]])
    #expect(throws: HarborError.self) { try plan.perform(Set(records.map(\.id)), journal: journal) }
    #expect(records.allSatisfy { !$0.isBackInPlace })
}
