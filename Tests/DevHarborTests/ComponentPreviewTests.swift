import Foundation
import Testing
@testable import HarborCore
@testable import DevHarbor

@Test func componentScannerChecksRootAndRejectsEscapesAndReplacements() throws {
    let fm = FileManager.default
    let base = fm.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
    let root = base.appending(path: "app")
    let outside = base.appending(path: "app-other")
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: base) }
    try fm.createDirectory(at: outside, withIntermediateDirectories: false)
    let link = root.appending(path: "link")
    try fm.createSymbolicLink(at: link, withDestinationURL: outside)
    let candidate = Candidate(title: "Data", subtitle: "", icon: "", bytes: 0, risk: .data,
                              operation: .trash(root, try Trash().identity(root)))
    let preview = ComponentScanner(item: candidate)
    #expect(try preview.size(root).isDirectory)
    #expect(throws: Error.self) { try preview.size(outside) }
    #expect(throws: Error.self) { try preview.size(link) }
    try fm.moveItem(at: root, to: base.appending(path: "moved"))
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    #expect(throws: Error.self) { try preview.size(root) }
}

@MainActor
@Test func inspectingBlockedFolderPreservesSelectionAndShowsNestedSizesAndDates() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
    let folder = root.appending(path: "children")
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let file = folder.appending(path: "example")
    try Data(repeating: 1, count: 65536).write(to: file)
    try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1234567890)], ofItemAtPath: file.path)
    try Data("hidden".utf8).write(to: root.appending(path: ".hidden"))
    let candidate = Candidate(title: "Data", subtitle: "", icon: "", bytes: try DiskScanner().size(root).bytes, risk: .data,
                              operation: .trash(root, try Trash().identity(root)), blockedReason: "Busy")
    let model = isolatedModel()
    model.page = .applications
    model.findings.items = [candidate]
    model.selected = ["app"]
    let preview = DiskSession(scanner: ComponentScanner(item: candidate))
    for url in [root, folder, file] {
        preview.analyze(url)
        for _ in 0..<200 where preview.busy { try await Task.sleep(for: .milliseconds(10)) }
        let scan = try #require(preview.scan)
        if url == root {
            #expect(scan.children.map { $0.url.lastPathComponent } == ["children", ".hidden"])
            #expect(scan.bytes == candidate.bytes)
        }
        if url == file {
            #expect(!scan.isDirectory)
            #expect(scan.activity?.date.timeIntervalSince1970 == 1234567890)
        }
    }
    preview.back()
    #expect(preview.scan?.children.first?.url.path == file.path)
    #expect(model.selected == ["app"] && model.disk.root == nil)
}

@Test func mixedGroupCheckboxLeavesManualAndBlockedItemsAlone() {
    func candidate(_ id: String, _ risk: Risk, _ block: String? = nil) -> Candidate {
        Candidate(title: id, subtitle: "", icon: "", bytes: 1234, risk: risk, operation: .android(id),
                  cacheGroup: "Build", blockedReason: block)
    }
    let items = [candidate("manual", .review), candidate("safe", .cache), candidate("blocked", .cache, "Busy")]
    for order in [items, Array(items.reversed())] {
        let group = CacheSection.sections(order)[0]
        #expect(group.lowRisk == ["avd:safe"])
        #expect(group.available.count == 2)
    }
}
