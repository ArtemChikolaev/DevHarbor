import Foundation
import Testing
@testable import HarborCore
@testable import DevHarbor

private func tile(_ path: String, _ id: String = "test.harbor", type: String = "file-tile") -> [String: Any] {
    ["tile-type": type, "tile-data": ["bundle-identifier": id, "file-data": ["_CFURLString": path]]]
}

@Test func dockMatchesOnlyLocalBundleAtItsExactPath() {
    let source = URL(filePath: "/Applications/Мой App.app")
    let target = URL(filePath: "/Users/test/.Trash/Мой App 2.app")
    let app = Application(url: source, name: "Мой App", bundleName: nil, bundleID: "test.harbor", version: "1")
    func match(_ entry: Any) -> Bool { DockShortcuts.matches(entry, app: app, destination: target) }
    #expect(match(tile(source.absoluteString + "/")))
    #expect(match(tile("/System/Volumes/Data" + source.path)))
    #expect(match(tile(target.absoluteString)))
    #expect(!match(tile(source.path, "another.id")))
    #expect(!match(tile(source.path, type: "directory-tile")))
    #expect(!match(tile("/Applications/Other/Мой App.app")))
    #expect(!match(tile("file://remote" + source.path)))
    #expect(!match(tile("https://example.com" + source.path)))
    #expect(!match(["tile-type": "spacer-tile"]))
}

@Test func dockRewritesOnlyMatchingTilesAfterVerifiedBundleMove() throws {
    let dir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
    let original = dir.appending(path: "Sample.app")
    let target = dir.appending(path: "Trash/Sample.app")
    let app = Application(url: original, name: "Sample", bundleName: nil, bundleID: "test.harbor", version: "1")
    let domain = "test.harbor.dock." + UUID().uuidString
    let prefs = try #require(UserDefaults(suiteName: domain))
    defer {
        prefs.removePersistentDomain(forName: domain)
        try? FileManager.default.removeItem(at: dir)
    }
    try FileManager.default.createDirectory(at: original, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
    let identity = try Trash().identity(original)
    let keep: [Any] = [tile("/Other/Sample.app"), ["tile-type": "spacer-tile"], tile("/Another.app")]
    prefs.set([tile(original.absoluteString)] + keep + [tile(original.path)], forKey: "persistent-apps")
    prefs.set([tile(target.absoluteString)], forKey: "recent-apps")
    prefs.set("unrelated", forKey: "orientation")
    prefs.synchronize()
    var result = Outcome()
    try DockShortcuts.update(after: result, app: app, domain: domain)
    #expect(prefs.array(forKey: "persistent-apps")?.count == 5)
    result.completedIDs = [app.id]
    result.receipts = [Receipt(id: UUID(), date: Date(), title: app.name, bytes: 42, original: original,
                               trashed: target, identity: identity, bundleID: app.bundleID)]
    try DockShortcuts.update(after: result, app: app, domain: domain)
    #expect(prefs.array(forKey: "persistent-apps")?.count == 5)
    try FileManager.default.moveItem(at: original, to: target)
    try DockShortcuts.update(after: result, app: app, domain: domain)
    prefs.synchronize()
    #expect((prefs.array(forKey: "persistent-apps") as NSArray?)?.isEqual(to: keep) == true)
    #expect(prefs.array(forKey: "recent-apps")?.isEmpty == true)
    #expect(prefs.string(forKey: "orientation") == "unrelated")
    try FileManager.default.moveItem(at: target, to: original)
    #expect(prefs.array(forKey: "persistent-apps")?.count == 3)
}
