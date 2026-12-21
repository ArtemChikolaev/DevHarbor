import Foundation
@testable import HarborCore
import Testing
@testable import DevHarbor

// Visiting History can reconcile pending Xcode reports. Never open the user's journal in tests.
@MainActor
func isolatedModel() -> Model {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    return Model(inventory: Inventory(home: dir, roots: [dir]), journal: Journal(directory: dir))
}

@MainActor
@Test func scanningSurvivesNavigation() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    try Data(repeating: 1, count: 65536).write(to: dir.appending(path: "sample"))
    let model = isolatedModel()
    model.analyze(dir, newRoot: true)
    #expect(model.busy)
    model.navigate(.history)
    #expect(model.disk.busy || model.disk.scan != nil)
    for _ in 0..<100 where model.disk.scan == nil {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(model.disk.scan?.children.count == 1)
    model.navigate(.disk)
    #expect(!model.busy)
    #expect(model.disk.scan?.children.count == 1)
}

@MainActor
@Test func cancelledScanStaysStoppedUntilExplicitRefresh() async throws {
    let model = isolatedModel()
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: url) }
    model.analyze(url)
    model.stop()
    model.navigate(.history)
    model.navigate(.disk)
    #expect(!model.busy && model.disk.cancelled)
    model.reload()
    for _ in 0..<100 where model.busy { try await Task.sleep(for: .milliseconds(10)) }
    #expect(!model.disk.cancelled && model.disk.scan != nil)
}

@MainActor
@Test func backUsesSnapshotAndRefreshInvalidatesIt() async throws {
    let session = DiskSession()
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let sub = root.appending(path: "child")
    try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    session.analyze(root)
    for _ in 0..<100 where session.busy { try await Task.sleep(for: .milliseconds(10)) }
    session.analyze(sub)
    session.back()
    #expect(!session.busy)
    #expect(session.scan?.children.count == 1)
    session.analyze(sub)
    session.refresh()
    session.back()
    #expect(session.busy)
    for _ in 0..<100 where session.busy { try await Task.sleep(for: .milliseconds(10)) }
    #expect(session.scan?.children.count == 1)
    #expect(session.root == root && !session.canGoBack)
}

@MainActor
@Test func cleanupMarksExistingDiskSnapshotStaleUntilExplicitRefresh() async throws {
    let model = isolatedModel()
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    model.analyze(root, newRoot: true)
    for _ in 0..<100 where model.busy { try await Task.sleep(for: .milliseconds(10)) }
    model.disk.markStale()
    model.navigate(.history)
    model.navigate(.disk)
    #expect(model.disk.stale && model.disk.scan != nil && !model.busy)
    model.reload()
    #expect(!model.disk.stale && model.busy)
    model.stop()
    model.navigate(.caches)
    model.stop()
    #expect(model.cancelled && !model.busy)
    model.navigate(.disk)
    #expect(!model.cancelled && model.disk.cancelled)
}

@MainActor
@Test func tabsKeepIndependentResultsUntilRefresh() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    let model = Model(inventory: Inventory(home: dir, roots: [dir]), journal: Journal(directory: dir))
    model.navigate(.applications)
    model.navigate(.history)
    #expect(model.scanningInBackground(.applications))
    for _ in 0..<500 where model.busy || model.scanning(.applications) {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(!model.busy && model.history.isEmpty)
    model.navigate(.applications)
    #expect(!model.busy && model.apps.isEmpty)
    model.query = "QA"
    let bundle = dir.appending(path: "QA.app/Contents")
    try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
    try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "qa.bundle"], format: .xml, options: 0)
        .write(to: bundle.appending(path: "Info.plist"))
    model.navigate(.history)
    #expect(!model.busy && model.query.isEmpty)
    model.navigate(.applications)
    #expect(!model.busy && model.query == "QA" && model.apps.isEmpty)
    model.reload()
    #expect(model.busy)
    for _ in 0..<500 where model.busy { try await Task.sleep(for: .milliseconds(10)) }
    let app = try #require(model.apps.first)
    model.inspect(app)
    for _ in 0..<500 where model.busy { try await Task.sleep(for: .milliseconds(10)) }
    #expect(model.problem == nil)
    model.navigate(.history)
    model.navigate(.applications)
    #expect(!model.busy && model.current == app)
    model.inspect(app)
    #expect(!model.busy && model.chosen.first?.id == app.id)
}

@MainActor
@Test func sharedOverviewAndCancelledSearchDoNotRestart() {
    let model = isolatedModel()
    model.loadIfNeeded()
    model.navigate(.caches)
    #expect(model.busy)
    model.stop()
    model.navigate(.overview)
    #expect(!model.busy && model.cancelled)
    model.navigate(.tools)
    model.stop()
    model.navigate(.disk)
    model.navigate(.tools)
    #expect(!model.busy && model.cancelled)
    model.reload()
    #expect(model.busy && !model.cancelled)
    model.stop()
}

@MainActor
@Test func revisitingFolderUsesCachedListing() async throws {
    let disk = DiskSession()
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let sub = root.appending(path: "sub")
    try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    for url in [root, sub] {
        disk.analyze(url)
        for _ in 0..<100 where disk.busy { try await Task.sleep(for: .milliseconds(10)) }
    }
    disk.back()
    disk.analyze(sub)
    #expect(!disk.busy && disk.scan != nil)
    disk.refresh()
    #expect(disk.busy)
    disk.stop()
}

@MainActor
@Test func completionOfBackgroundSearchCannotResurrectRemovedRows() async throws {
    let search = SearchSession()
    let item = Candidate(title: "Removed", subtitle: "", icon: "", bytes: 42, risk: .permanent,
                         operation: .android("Example"))
    var result = Findings()
    result.items = [item]
    search.start({ [result] in result }) { search.publish($0) }
    search.remove([item.id])
    for _ in 0..<100 where search.busy { try await Task.sleep(for: .milliseconds(10)) }
    #expect(!search.busy && search.findings.items.isEmpty)
    search.start({ [result] in result }) { search.publish($0) }
    for _ in 0..<100 where search.busy { try await Task.sleep(for: .milliseconds(10)) }
    #expect(search.findings.items.map(\.id) == [item.id])
}

@MainActor
@Test func choosingSameRootRetriesAndRefreshesCachedChildren() async throws {
    let disk = DiskSession()
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let child = root.appending(path: "child")
    defer { try? FileManager.default.removeItem(at: root) }
    disk.analyze(root, newRoot: true)
    for _ in 0..<200 where disk.busy { try await Task.sleep(for: .milliseconds(10)) }
    #expect(disk.problem != nil)
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    disk.analyze(root, newRoot: true)
    #expect(disk.busy && disk.problem == nil)
    disk.stop()
    disk.analyze(root, newRoot: true)
    #expect(disk.busy && !disk.cancelled)
    for _ in 0..<200 where disk.busy { try await Task.sleep(for: .milliseconds(10)) }
    try #require(disk.scan?.children.count == 1)
    disk.analyze(child)
    for _ in 0..<200 where disk.busy { try await Task.sleep(for: .milliseconds(10)) }
    disk.back()
    try Data(repeating: 1, count: 8192).write(to: child.appending(path: "new"))
    disk.analyze(root, newRoot: true)
    #expect(disk.busy && !disk.canGoBack)
    for _ in 0..<200 where disk.busy { try await Task.sleep(for: .milliseconds(10)) }
    #expect((disk.scan?.bytes ?? 0) > 0)
    disk.analyze(child)
    for _ in 0..<200 where disk.busy { try await Task.sleep(for: .milliseconds(10)) }
    #expect(disk.scan?.children.count == 1)
}

@MainActor
@Test func restoreStatusFollowsApplicationAndHistoryUntilDismissed() async throws {
    let model = isolatedModel()
    model.page = .history
    let bundle = Receipt(id: UUID(), date: .now, title: "Test.app", bytes: 42,
                         original: URL(filePath: "/Applications/Test.app"), trashed: nil,
                         identity: nil, bundleID: "org.example.test")
    model.runRestore(title: bundle.title, bundle: bundle) {}
    for _ in 0..<150 where model.busy { try await Task.sleep(for: .milliseconds(20)) }
    try #require(model.restoredBundle == bundle)
    let status = model.status
    model.navigate(.applications)
    #expect(model.restoredBundle == bundle && model.status == status)
    model.navigate(.history)
    #expect(model.restoredBundle == bundle && model.status == status)
    model.status = nil
    model.navigate(.applications)
    #expect(model.restoredBundle == nil && model.status == nil)
    model.status = "Перемещено в Корзину"
    model.navigate(.history)
    #expect(model.status == nil)
}
