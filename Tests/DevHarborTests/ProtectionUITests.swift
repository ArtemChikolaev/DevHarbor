import Foundation
import Testing
@testable import HarborCore
@testable import DevHarbor

@MainActor
@Test func ruleChangesApplyToExistingScansAndPersist() throws {
    let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let journal = Journal(directory: dir)
    let model = Model(journal: journal)
    model.page = .android
    let item = Candidate(title: "AVD", subtitle: "", icon: "", bytes: 42, risk: .permanent, operation: .android("Demo"))
    model.findings.items = [item]
    model.toggle(item.id)
    #expect(model.chosen.count == 1)
    model.changeRule(.item(item))
    #expect(model.selected.isEmpty && model.visibleResources.first?.blockedReason != nil)
    let next = Model(journal: journal)
    next.page = .android
    next.findings.items = [item]
    next.selectVisible { _ in true }
    #expect(next.chosen.isEmpty)
    next.changeRule(.item(item), remove: true)
    next.selectVisible { _ in true }
    #expect(next.chosen.count == 1)
    try Data([0]).write(to: dir.appending(path: "exclusions.json"))
    next.readRules()
    #expect(next.rulesError != nil && next.chosen.isEmpty)
}

private struct FixedScan: Measuring {
    func measure(_ root: URL, details: Bool, progress: ProgressSink) throws -> Scan {
        var scan = Scan()
        scan.children = Array(repeating: Entry(url: root, bytes: 42, folder: false),
                              count: root.lastPathComponent == "large" ? 50000 : 1)
        return scan
    }
}

@MainActor
@Test func snapshotRetentionIsBoundedAndLargeDirectoriesAreNotCached() async throws {
    let session = DiskSession(scanner: FixedScan())
    for i in 0..<100 {
        session.analyze(URL(filePath: "/sample/\(i)"))
        while session.busy { try await Task.sleep(for: .milliseconds(2)) }
        #expect(session.cachedCount <= 12)
    }
    session.analyze(URL(filePath: "/sample/large"))
    while session.busy { try await Task.sleep(for: .milliseconds(2)) }
    #expect(session.scan?.children.count == 50000)
    session.back()
    #expect(!session.busy)
    session.analyze(URL(filePath: "/sample/large"))
    #expect(session.busy)
    session.stop()
    session.analyze(URL(filePath: "/sample/0"))
    #expect(session.busy)
    session.stop()
}
