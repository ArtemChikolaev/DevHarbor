import Foundation
import Testing
@testable import DevHarbor

@MainActor
@Test func scanningSurvivesNavigation() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    try Data(repeating: 1, count: 65536).write(to: dir.appending(path: "sample"))
    let model = Model()
    model.analyze(dir, newRoot: true)
    #expect(model.busy)
    model.navigate(.history)
    #expect(!model.busy)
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
    let model = Model()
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
