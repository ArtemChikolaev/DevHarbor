import Foundation
import Testing
@testable import HarborCore
@testable import DevHarbor

@MainActor
@Test func androidTabsKeepOnlyVisibleEligibleSelections() {
    let model = isolatedModel()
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
    let model = isolatedModel()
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
    let model = isolatedModel()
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
    let model = isolatedModel()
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

@MainActor
@Test func missingDeviceSelectionRespectsRuntimeAndBlocksActiveDevices() {
    let model = isolatedModel()
    model.page = .simulators
    func phone(_ profile: String, missing: Bool = true, active: Bool = false) -> Candidate {
        Candidate(title: "Phone", subtitle: "", icon: "", bytes: 42, risk: .permanent,
                  operation: .simulator(UUID()), missingRuntime: missing,
                  blockedReason: active ? "Запущен" : nil, runtimeID: profile)
    }
    let allowed = phone("iOS-18-3")
    model.findings.items = [allowed, phone("iOS-18-3", active: true), phone("iOS-18-3", missing: false), phone("iOS-18-1")]
    model.selectedRuntime = "iOS-18-3"
    model.missingOnly = true
    model.selectVisible { $0.missingRuntime }
    #expect(model.visibleResources.count == 2 && model.chosen.map(\.id) == [allowed.id])
}

@MainActor
@Test func runtimeHistoryShowsLateConfirmationOnceAndExportsResidualSizes() throws {
    let model = isolatedModel()
    let target = RuntimeTarget(image: UUID(), profile: "iOS-18-3", build: "22D8075", deviceIDs: [])
    let item = Candidate(title: "iOS 18.3.1", subtitle: "", icon: "", bytes: 8600000000, risk: .permanent,
                         operation: .runtime(target))
    var report = CleanupReport([item], title: "Xcode")
    report.finished = true
    report.rows[0].reason = CleanupReport.waitingForRuntime
    model.reports = [report]
    #expect(model.operations.isEmpty && !report.summary.contains("0 из 1"))
    report.rows[0].state = .removed
    report.rows[0].reason = nil
    report.runtimeCheckedAt = Date()
    report.remainingDevices = 15
    report.remainingDeviceBytes = 275000000
    report.retainedAssetBytes = 8990000000
    model.reports = [report]
    #expect(model.operations.map(\.id) == [report.id])
    #expect(report.details.contains("Системный DMG") && report.details.contains("Остались симуляторы • 15"))
    model.history = [try #require(report.confirmedRuntimeRecord)]
    #expect(model.operations.first?.records.count == 1)
}

@MainActor
@Test func diskSearchUsesSameHomePathsAsCleanup() {
    let model = isolatedModel()
    model.page = .junk
    let path = URL.homeDirectory.appending(path: "Library/Caches/sample")
    let key = Identity(device: 1, inode: 1, created: 1, nanos: 0)
    let item = Candidate(title: "Example", subtitle: "", icon: "", bytes: 42, risk: .cache,
                         operation: .trash(path, key))
    model.findings.items = [item]
    model.findOnDisk(URL(filePath: "/System/Volumes/Data" + path.path))
    #expect(model.visibleResources.map(\.id) == [path.path])
    model.query = "~/Library/Caches/sample/"
    #expect(model.visibleResources.count == 1)
    model.query = "/"
    #expect(model.visibleResources.count == 1)
    model.query = "/System/Volumes/Data/Users2"
    #expect(model.visibleResources.isEmpty)
}

@MainActor
@Test func dockerRefreshesAfterContainerAppearsDuringConfirmation() async throws {
    struct LinkedImage: CommandRunning {
        let id = "sha256:" + String(repeating: "a", count: 64)

        func run(_ tool: Tool, _ args: [String]) throws -> Data {
            #expect(tool == .docker)
            if args.starts(with: ["image", "ls"]) {
                return Data(#"{"ID":"\#(id)","Repository":"demo","Tag":"latest","Size":"2GB"}"#.utf8)
            }
            guard args.starts(with: ["system", "df"]) else {
                Issue.record("Unexpected Docker command \(args)")
                return Data()
            }
            guard args.contains("-v") else { return Data() }
            return Data(#"{"Images":[{"ID":"\#(id)","Containers":"1","SharedSize":"0B","UniqueSize":"2GB"}]}"#.utf8)
        }
    }

    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let cli = LinkedImage()
    let model = Model(inventory: Inventory(home: dir, roots: [dir]), journal: Journal(directory: dir),
                      resources: Resources(cli: cli))
    model.page = .docker
    model.query = "demo"
    model.findings.items = [Candidate(title: "demo:latest", subtitle: "", icon: "", bytes: nil,
                                      risk: .permanent, operation: .image(cli.id))]
    model.selected = [cli.id]
    model.perform()
    for _ in 0..<300 where model.busy || model.changing {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(model.latest?.completed == 0)
    #expect(model.latest?.issues.first?.contains("контейнер") == true)
    #expect(model.query == "demo" && model.selected.isEmpty)
    #expect(model.visibleResources.first?.blockedReason == "Есть контейнеры")
}

@MainActor
@Test func developerSearchIncludesManagedPathsAndHomeAbbreviation() {
    let model = isolatedModel()
    model.page = .android
    let device = Candidate(title: "Demo", subtitle: "", icon: "", bytes: 42, risk: .permanent,
                           operation: .android("Demo"), managedPaths: [.homeDirectory.appending(path: ".android/avd/Demo.avd")])
    let other = Candidate(title: "NDK", subtitle: "", icon: "", bytes: 42, risk: .permanent, operation: .sdk("ndk;34"))
    model.findings.items = [device, other]
    model.selectVisible { _ in true }
    for query in ["~/.android/avd", "/System/Volumes/Data" + URL.homeDirectory.path + "/.android", "Demo.avd"] {
        model.query = query
        #expect(model.chosen.map(\.id) == [device.id])
        #expect(model.visibleResources.map(\.id) == [device.id])
    }
}

@MainActor
@Test func resetEmptyResultsClearsOnlyCurrentFiltersAndNeverReselects() {
    let model = isolatedModel()
    model.page = .android
    model.androidPane = .images
    model.query = "Android"
    model.page = .simulators
    model.findings.items = [Candidate(title: "Phone", subtitle: "", icon: "", bytes: 42, risk: .permanent,
                                     operation: .simulator(UUID()), runtimeID: "iOS")]
    model.selectVisible { _ in true }
    model.missingOnly = true
    model.selectedRuntime = "other"
    model.query = "none"
    model.age = .old
    #expect(model.hasFilters && model.visibleResources.isEmpty)
    model.showDevices()
    #expect(!model.hasFilters && model.selected.isEmpty && model.visibleResources.count == 1)
    model.page = .android
    #expect(model.hasFilters && model.query == "Android" && model.androidPane == .images)
    model.resetFilters()
    #expect(!model.hasFilters && model.androidPane == .all)
}
