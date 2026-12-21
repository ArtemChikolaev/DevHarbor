import Foundation
import Testing
@testable import HarborCore
@testable import DevHarbor

@Test func treemapPreservesAreaAndNeverOverlaps() {
    let weights: [Int64] = [65, 17, 10, 4, 3, 1, 0]
    for bounds in [CGRect(x: 0, y: 0, width: 100, height: 100), CGRect(x: 3, y: 4, width: 250, height: 40)] {
        let tiles = MapTile.layout(weights, in: bounds)
        #expect(tiles.count == 6)
        for tile in tiles {
            let frame = tile.frame
            #expect(abs(frame.width * frame.height - Double(weights[tile.id]) * 100) < 0.0001)
            #expect(bounds.insetBy(dx: -0.01, dy: -0.01).contains(frame))
            for other in tiles where other.id != tile.id {
                #expect(!frame.insetBy(dx: 0.001, dy: 0.001).intersects(other.frame))
            }
        }
        #expect(MapTile.layout([0, 0], in: bounds).isEmpty)
    }
}

@Test func diskFiltersCombineSizeAgeAndExtension() {
    let old = Activity(Date().addingTimeInterval(-120 * 86400), source: .modified)
    let rows = [Entry(url: URL(filePath: "/one.ZIP"), bytes: 2_000_000, folder: false, activity: old),
                Entry(url: URL(filePath: "/two.zip"), bytes: 500, folder: false, activity: old),
                Entry(url: URL(filePath: "/folder.zip"), bytes: 3_000_000, folder: true, activity: old)]
    let filter = DiskFilter(minimumMB: 1, suffix: " .zip ")
    #expect(filter.apply(rows, age: .old).map(\.id) == ["/one.ZIP"])
    #expect(filter.apply(rows, age: .recent).isEmpty)
    #expect(DiskFilter().apply(rows, age: .all).count == 3)
}

private func cache(_ path: String, _ date: Date? = nil) -> Candidate {
    let key = Identity(device: 1, inode: 2, created: 3, nanos: 0)
    return Candidate(title: "cache", subtitle: "", icon: "", bytes: 2_000_000, risk: .cache,
                     operation: .trash(URL(filePath: path), key), smartSource: .junk, junk: .caches,
                     activity: date.map { Activity($0, source: .modified) })
}

@MainActor
@Test func profileFiltersNeverSelectProtectedOrPermanentResources() {
    let model = isolatedModel()
    model.page = .junk
    let old = Date().addingTimeInterval(-45 * 86400)
    let keep = cache("/keep", old)
    let allowed = cache("/other/cache", old)
    let blocked = cache("/protected", old)
    let image = Candidate(title: "Docker", subtitle: "", icon: "", bytes: 8_000_000, risk: .permanent,
                          operation: .image("abc"), smartSource: .docker)
    model.rules = [.path(blocked.id)]
    model.policy = ExclusionPolicy(model.rules)
    model.findings.items = [keep, allowed, blocked, cache("/new", Date()), cache("/unknown"), image]
    model.selected = [keep.id]
    let profile = CleanupProfile(name: "QA", categories: [.junk], minimumDays: 30, minimumMB: 1,
                                 onlySafe: true, excludedPaths: ["/keep/nested"])
    model.applyProfile(profile)
    #expect(model.selected.isEmpty && model.visibleResources.map(\.id) == [allowed.id])
    model.selectVisible { _ in true }
    #expect(model.chosen.map(\.id) == [allowed.id])
    model.applyProfile(CleanupProfile(name: "Docker", categories: [.docker]))
    model.selectVisible { _ in true }
    #expect(model.visibleResources.map(\.id) == ["abc"] && model.chosen.isEmpty)
    model.applyProfile(nil)
    #expect(model.visibleResources.count == 6 && model.selected.isEmpty)
}

@Test func monitorRequiresOptInAndThrottlesNotifications() {
    let now = Date()
    var options = Options()
    #expect(!options.due(at: now) && !options.canNotify(at: now))
    options.monitoring = true
    #expect(options.due(at: now) && !options.canNotify(at: now))
    options.lastCheck = now
    options.notifications = true
    options.lastNotice = now
    #expect(!options.due(at: now) && !options.canNotify(at: now))
    let tomorrow = now.addingTimeInterval(86400)
    #expect(options.due(at: tomorrow) && options.canNotify(at: tomorrow))
    options.firstRun = now.addingTimeInterval(-35 * 86400)
    let volume = Volume(name: "test", capacity: 100_000_000_000, used: nil, free: 8_000_000_000, important: nil)
    let prior = SpaceSample(volume, caches: 1_000_000_000)
    let sample = SpaceSample(volume, date: now, caches: 6_000_000_000)
    #expect(options.warnings(sample, previous: prior, largestBuild: 6_000_000_000).count == 4)
    options.lastCleanup = now
    options.freeGB = 0
    #expect(options.warnings(sample, previous: nil, largestBuild: nil).isEmpty)
}

@MainActor
@Test func scheduledScanStoresOnlyOptedInPathsAndRespectsCadence() async throws {
    let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
    let directory = home.appending(path: "state")
    let folder = home.appending(path: "Library/Caches")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }
    let file = folder.appending(path: "sample")
    try Data(count: 65536).write(to: file)
    let analytics = Analytics(directory: directory, home: home)
    await analytics.tick()
    #expect(!analytics.running && analytics.history.snapshots.isEmpty)
    analytics.options.profiles.append(CleanupProfile(name: "QA", categories: [.junk]))
    analytics.options.watchedPath = folder.path
    analytics.options.monitoring = true
    await analytics.tick()
    for _ in 0..<300 where analytics.running { try await Task.sleep(for: .milliseconds(10)) }
    #expect(analytics.issue == nil)
    #expect(analytics.history.samples.last?.caches != nil)
    #expect(analytics.history.snapshots.first?.root == folder.path)
    let restarted = Analytics(directory: directory, home: home)
    await restarted.update(.load)
    await restarted.tick()
    #expect(!restarted.running && restarted.history.snapshots.count == 1)
    #expect(restarted.options.profiles.last?.name == "QA")
    #expect(try Data(contentsOf: file).count == 65536)
}

@MainActor
@Test func redundantMenuInsertionDoesNotRecreateSettingsOrPublishUpdates() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let analytics = Analytics(directory: dir, home: dir)
    analytics.setMenuBar(false)
    #expect(!FileManager.default.fileExists(atPath: dir.path))
    analytics.setMenuBar(true)
    #expect(Analytics(directory: dir, home: dir).options.menuBar)
    let file = dir.appending(path: "preferences-v1.json")
    let before = try Trash().identity(file.resolvingSymlinksInPath())
    for _ in 0..<100 { analytics.setMenuBar(true) }
    #expect(try Trash().identity(file.resolvingSymlinksInPath()) == before)
    analytics.setMenuBar(false)
    #expect(!Analytics(directory: dir, home: dir).options.menuBar)
}

@MainActor
private final class FakeNotifier: StorageNotifier {
    var permitted = false
    var fail = false
    var deliveries: [[String]] = []
    func request() async throws -> Bool { permitted }
    func deliver(_ messages: [String]) async throws {
        if fail { throw HarborError("Unavailable") }
        deliveries.append(messages)
    }
}

@MainActor
@Test func deniedNotificationsAndFailedDeliveryDoNotConsumeCooldown() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let fake = FakeNotifier()
    let analytics = Analytics(directory: dir, home: dir, notifier: fake)
    analytics.options.monitoring = true
    let now = Date()
    analytics.enableNotifications()
    for _ in 0..<50 where analytics.notificationStatus == nil { await Task.yield() }
    #expect(!analytics.options.notifications && analytics.notificationStatus != nil)
    try await analytics.sendIfNeeded(["low"], at: now)
    #expect(fake.deliveries.isEmpty)
    fake.permitted = true
    analytics.enableNotifications()
    for _ in 0..<50 where !analytics.options.notifications { await Task.yield() }
    #expect(analytics.options.notifications && analytics.notificationStatus == nil)
    fake.fail = true
    do {
        try await analytics.sendIfNeeded(["low"], at: now)
        Issue.record("Expected failure")
    } catch { #expect(analytics.options.lastNotice == nil) }
    fake.fail = false
    try await analytics.sendIfNeeded([], at: now)
    try await analytics.sendIfNeeded(["low", "growth"], at: now)
    try await analytics.sendIfNeeded(["growth"], at: now.addingTimeInterval(60))
    #expect(fake.deliveries == [["low", "growth"]])
    #expect(analytics.options.lastNotice == now)
    analytics.options.monitoring = false
    try await analytics.sendIfNeeded(["low"], at: now.addingTimeInterval(86401))
    #expect(fake.deliveries.count == 1)
}

@MainActor
@Test func cancellingSnapshotDoesNotRecordPartialResults() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let analytics = Analytics(directory: dir, home: dir)
    analytics.rescan(dir.path)
    let task = try #require(analytics.rescanTask)
    task.cancel()
    await task.value
    #expect(!analytics.saving && analytics.history.snapshots.isEmpty && analytics.issue == nil)
}
