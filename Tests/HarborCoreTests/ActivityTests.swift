import Foundation
import Testing
@testable import HarborCore

@Test func ageBoundariesAndMissingTimestamps() {
    let now = Date()
    for (days, expected) in [(0, AgeFilter.recent), (29, .recent), (30, .month), (90, .month), (91, .old)] {
        let activity = Activity(now.addingTimeInterval(-Double(days) * 86400), source: .usage)
        #expect(AgeFilter.allCases.filter { $0.matches(activity, now: now) } == [.all, expected])
    }
    #expect(AgeFilter.allCases.filter { $0.matches(nil, now: now) } == [.all, .unknown])
}

@Test func staleSelectionRespectsRecentLaunchLocksAndMissingDates() {
    var device = Candidate(title: "Demo", subtitle: "", icon: "", bytes: nil, risk: .permanent,
                           operation: .simulator(UUID()), missingRuntime: true)
    #expect(!device.isStaleDevice())
    device.activity = Activity(Date(), source: .launch)
    #expect(!device.isStaleDevice())
    device.activity = Activity(Date(timeIntervalSinceNow: -99 * 86400), source: .bootUnknown)
    #expect(!device.isStaleDevice())
    device.activity = Activity(Date(timeIntervalSinceNow: -42 * 86400), source: .launch)
    #expect(device.isStaleDevice())
    device.missingRuntime = false
    #expect(!device.isStaleDevice())
    device.activity = Activity(Date(timeIntervalSinceNow: -91 * 86400), source: .launch)
    #expect(device.isStaleDevice())
    device.blockedReason = "Busy"
    #expect(!device.isStaleDevice())
}

@Test func separateCacheEntriesAndMostRecentContent() throws {
    let box = try Sandbox()
    let fresh = try box.file("Library/Developer/Xcode/DerivedData/Demo/data")
    let expired = try box.file("Library/Application Support/Code/CachedExtensionVSIXs/demo-0.1")
    try box.file("Library/Application Support/Code/CachedExtensionVSIXs/demo-0.2")
    try box.file(".gradle/wrapper/dists/gradle-9/bin")
    for item in [fresh.deletingLastPathComponent(), expired] {
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -100 * 86400)],
                                              ofItemAtPath: item.path)
    }
    let report = try box.inventory.caches()
    #expect(report.items.count == 4)
    #expect(report.items.filter { AgeFilter.old.matches($0.activity) }.map(\.id) == [expired.path])
    #expect(report.items.filter { $0.risk == .data }.map(\.title) == ["gradle-9"])
    #expect(try DiskScanner().measure(fresh.deletingLastPathComponent().deletingLastPathComponent())
        .children.first?.activity?.days(at: Date()) == 0)
    let target = try #require(report.items.first { $0.id == expired.path })
    let open = try FileHandle(forReadingFrom: expired)
    defer { try? open.close() }
    #expect(try box.inventory.caches().items.first { $0.id == expired.path }?.blockedReason != nil)
    #expect(throws: HarborError.self) { try box.inventory.checkContents(target, at: expired, open: OpenFiles()) }
}
