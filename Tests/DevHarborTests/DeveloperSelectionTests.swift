import Foundation
import Testing
@testable import HarborCore
@testable import DevHarbor

@MainActor
@Test func androidTabsKeepOnlyVisibleEligibleSelections() {
    let model = Model()
    model.page = .android
    let device = Candidate(title: "AVD", subtitle: "", icon: "", bytes: 42, risk: .permanent, operation: .android("Demo"))
    let image = Candidate(title: "Image", subtitle: "", icon: "", bytes: 42, risk: .permanent,
                          operation: .sdk("system-images;android-34;google;arm64"))
    let used = Candidate(title: "Linked", subtitle: "", icon: "", bytes: 42, risk: .permanent,
                         operation: .sdk("system-images;android-35;google;arm64"), blockedReason: "Нужен AVD", sdkUsers: ["Demo"])
    let ndk = Candidate(title: "NDK", subtitle: "", icon: "", bytes: 42, risk: .permanent, operation: .sdk("ndk;34"))
    model.findings.items = [device, image, used, ndk]
    model.selectVisible { _ in true }
    #expect(model.chosen.count == 3)
    model.androidPane = .images
    #expect(model.visibleResources.count == 2 && model.chosen.map(\.id) == [image.id])
    model.androidPane = .unused
    #expect(model.visibleResources.map(\.id) == [image.id])
    model.androidPane = .sdk
    #expect(model.selected.isEmpty && model.visibleResources.map(\.id) == [ndk.id])
    model.androidPane = .devices
    #expect(model.visibleResources.map(\.id) == [device.id])
}

@MainActor
@Test func simulatorScopeCannotKeepHiddenDevicesSelected() {
    let model = Model()
    model.page = .simulators
    model.findings.items = ["one", "two"].map {
        Candidate(title: "Phone", subtitle: "", icon: "", bytes: 42, risk: .permanent,
                  operation: .simulator(UUID()), runtimeID: $0)
    }
    model.selectVisible { _ in true }
    model.selectedRuntime = "two"
    #expect(model.chosen.map(\.runtimeID) == ["two"])
    model.selectedRuntime = nil
    #expect(model.visibleResources.count == 2 && model.selected.count == 1)
}

@MainActor
@Test func runtimeReviewUsesOnlyTheRequestedUnblockedImage() {
    let model = Model()
    model.page = .xcode
    let items = ["A","B","C"].map { build in
        let target = RuntimeTarget(image: UUID(), profile: "iOS", build: build, deviceIDs: [])
        return Candidate(title: "iOS", subtitle: build, icon: "", bytes: 42, risk: .permanent,
                         operation: .runtime(target), blockedReason: build == "C" ? "Booted" : nil)
    }
    model.findings.items = items
    model.reviewRuntime(items[2].id)
    #expect(!model.confirmation)
    model.selected = [items[0].id]
    model.reviewRuntime(items[1].id)
    #expect(model.confirmation && model.chosen.map(\.id) == [items[1].id])
    #expect(!XcodePane.caches.includes(items[1]))
    var report = CleanupReport(model.chosen, title: "Xcode")
    var outcome = Outcome()
    outcome.completedIDs = [items[1].id]
    report.finish(outcome)
    #expect(report.estimate.contains("42") && !report.details.contains("В Корзину"))
}

@MainActor
@Test func smartFilterSeparatesManagedResourcesAndKeepsOnlyVisiblePaths() {
    let model = Model()
    model.page = .junk
    func file(_ path: String, _ risk: Risk) -> Candidate {
        Candidate(title: path, subtitle: "", icon: "", bytes: 42, risk: risk,
                  operation: .trash(URL(filePath: path), Identity(device: 0, inode: 1, created: 0, nanos: 0)),
                  junk: .caches, activity: Activity(Date(), source: .modified))
    }
    let managed = Candidate(title: "Phone", subtitle: "", icon: "", bytes: 10, risk: .permanent,
                            operation: .simulator(UUID()), smartSource: .simulators)
    var locked = file("/tmp/test/blocked", .cache)
    locked.blockedReason = "Busy"
    model.findings.items = [file("/tmp/test/cache", .cache), file("/tmp/test2/data", .review), locked, managed]
    model.toggle(managed.id)
    #expect(model.chosen.isEmpty && model.selected.isEmpty)
    model.selectVisible { _ in true }
    #expect(model.chosen.count == 2 && !model.selected.contains(managed.id))
    model.smartFilter = .safe
    #expect(model.chosen.map(\.id) == ["/tmp/test/cache"])
    model.smartFilter = .manual
    #expect(model.chosen.isEmpty && model.visibleResources.count == 2)
    model.smartFilter = .blocked
    #expect(model.visibleResources.map(\.id) == [locked.id])
    model.findOnDisk(URL(filePath: "/tmp/test"))
    #expect(model.visibleResources.map(\.id) == ["/tmp/test/cache", locked.id])
    model.query = "/tmp/test/cache/entry"
    #expect(model.visibleResources.map(\.id) == ["/tmp/test/cache"])
}
