import Foundation
import Testing
@testable import HarborCore
@testable import DevHarbor

@MainActor
@Test func filtersNeverDeleteHiddenOrBlockedItems() {
    let model = isolatedModel()
    model.page = .simulators
    let old = Activity(Date(timeIntervalSinceNow: -100 * 86400), source: .launch)
    model.findings.items = [
        Candidate(title: "Phone", subtitle: "iOS", icon: "", bytes: 42, risk: .permanent,
                  operation: .simulator(UUID()), activity: old, missingRuntime: true),
        Candidate(title: "Tablet", subtitle: "iOS", icon: "", bytes: 54, risk: .permanent,
                  operation: .simulator(UUID()), activity: Activity(Date(), source: .launch)),
        Candidate(title: "Locked", subtitle: "Android", icon: "", bytes: 78, risk: .permanent,
                  operation: .android("Locked"), activity: old, blockedReason: "Busy")
    ]
    model.selectVisible { _ in true }
    #expect(model.chosen.count == 2)
    model.missingOnly = true
    #expect(model.chosen.map(\.title) == ["Phone"])
    model.missingOnly = false
    model.age = .recent
    #expect(model.selected.isEmpty)
    model.selectVisible { _ in true }
    #expect(model.chosen.map(\.title) == ["Tablet"])
    model.query = "Phone"
    #expect(model.selected.isEmpty)
    model.age = .all
    model.selectVisible { $0.isStaleDevice() }
    #expect(model.chosen.map(\.title) == ["Phone"])
    #expect(model.actionTitle == "Удалить…")
}

@MainActor
@Test func changingAppFilterClearsDetails() {
    let model = isolatedModel()
    model.page = .applications
    let app = Application(url: URL(filePath: "/Applications/Example.app"), name: "Example", bundleName: nil,
                          bundleID: "test.example", version: "1", activity: Activity(Date(), source: .usage))
    model.apps = [app]
    model.current = app
    model.selected = [app.id]
    #expect(model.actionTitle == "Удалить приложение…")
    model.age = .old
    #expect(model.current == nil && model.selected.isEmpty)
}

@MainActor
@Test func hidingRecentJunkRemovesItFromSelection() {
    let model = isolatedModel()
    model.page = .junk
    model.findings.items = [1, 7, 9].map { days in
        Candidate(title: "Cache", subtitle: "", icon: "", bytes: 42, risk: .review,
                  operation: .android("demo-\(days)"), junk: .caches,
                  activity: Activity(Date(timeIntervalSinceNow: Double(days) * -86400), source: .modified),
                  blockedReason: days == 9 ? "Busy" : nil)
    }
    model.selectVisible { _ in true }
    #expect(model.chosen.count == 2)
    model.hideRecent = true
    #expect(model.visibleResources.count == 2)
    #expect(model.chosen.map(\.id) == ["avd:demo-7"])
    model.hideRecent = false
    #expect(model.selected.count == 1)
}

@MainActor
@Test func safeJunkCheckboxRespectsGroupsFiltersAndManualChoices() {
    let model = isolatedModel()
    model.page = .junk
    func item(_ name: String, _ kind: JunkKind, _ risk: Risk, busy: Bool = false) -> Candidate {
        Candidate(title: name, subtitle: "", icon: "", bytes: 100, risk: risk,
                  operation: .trash(URL(filePath: "/tmp/" + name), Identity(device: 0, inode: 1, created: 0, nanos: 0)),
                  junk: kind, activity: Activity(Date(), source: .modified), blockedReason: busy ? "Busy" : nil)
    }
    model.findings.items = [item("pip", .packages, .cache), item("npm", .packages, .cache),
                            item("gradle", .packages, .review), item("busy", .packages, .cache, busy: true),
                            item("log", .logs, .disposable), item("fresh", .logs, .review),
                            item("manual", .downloads, .review), item("project", .projects, .review)]
    model.toggle("/tmp/manual")
    model.setSafeJunk(true, group: .packages)
    #expect(model.chosen.map(\.title) == ["pip", "npm", "manual"])
    model.setSafeJunk(true)
    #expect(model.chosen.map(\.title) == ["pip", "npm", "log", "manual"])
    model.setSafeJunk(false, group: .packages)
    #expect(model.chosen.map(\.title) == ["log", "manual"])
    model.setSafeJunk(false)
    #expect(model.chosen.map(\.title) == ["manual"])
    model.query = "npm"
    model.setSafeJunk(true)
    model.query = ""
    #expect(model.chosen.map(\.title) == ["npm"])
}

@MainActor
@Test func toolAndCacheBulkSelectionRespectsVisibilityAndProtection() {
    let model = isolatedModel()
    func item(_ name: String, _ risk: Risk, locked: Bool = false) -> Candidate {
        Candidate(title: name, subtitle: "", icon: "", bytes: 42, risk: risk, operation: .android(name),
                  junk: .caches, cacheGroup: "Tools", blockedReason: locked ? "Busy" : nil)
    }
    model.page = .tools
    model.findings.items = [item("Index", .cache), item("Pkg", .review), item("Used", .cache, locked: true)]
    model.setSafeTools(true)
    #expect(model.chosen.map(\.title) == ["Index"])
    model.toggle("avd:Pkg")
    model.setSafeTools(false, group: "Tools")
    #expect(model.chosen.map(\.title) == ["Pkg"])
    let cacheResults = model.findings
    model.page = .junk
    model.findings = cacheResults
    model.query = "Index"
    model.selectAvailableCaches()
    #expect(model.chosen.map(\.title) == ["Index"])
    model.query = ""
    model.selectAvailableCaches()
    #expect(model.chosen.map(\.title) == ["Index", "Pkg"])
}

@MainActor
@Test func launchingAppCancelsReviewAndBlocksSelectionUntilQuit() {
    let model = isolatedModel()
    model.page = .applications
    let app = Application(url: URL(filePath: "/Applications/Example.app"), name: "Example",
                          bundleName: nil, bundleID: "test.example", version: "1")
    model.current = app
    let key = Identity(device: 1, inode: 1, created: 1, nanos: 0)
    model.findings.items = [Candidate(title: app.name, subtitle: "", icon: "", bytes: 42, risk: .data,
                                      operation: .trash(app.url, key))]
    model.selectBundle(app)
    model.confirmation = true
    model.updateRunningApps([app.bundleID])
    #expect(!model.confirmation && model.selected.isEmpty && model.currentRunning)
    model.selectBundle(app)
    #expect(model.selected.isEmpty && model.visibleResources.first?.blockedReason != nil)
    model.updateRunningApps([])
    #expect(model.selected.isEmpty)
    model.selectBundle(app)
    #expect(model.chosen.map(\.id) == [app.id])
}

@MainActor
@Test func cancellingInspectionKeepsFilteredAppListAvailable() {
    let model = isolatedModel()
    model.page = .applications
    let app = Application(url: URL(filePath: "/Applications/Example.app"), name: "Example",
                          bundleName: nil, bundleID: "test.example", version: "1")
    model.apps = [app]
    model.query = "Example"
    model.inspect(app)
    model.stop()
    #expect(!model.busy && !model.cancelled && model.current == nil)
    #expect(model.filteredApps == [app] && model.query == "Example")
}

@Test func reportSeparatesValidationFailuresFromUnconfirmedMoves() {
    let item = Candidate(title: "Example", subtitle: "", icon: "", bytes: nil, risk: .permanent,
                         operation: .sdk("example"))
    var report = CleanupReport([item], title: "Test")
    var outcome = Outcome(failure: "Changed")
    outcome.errors[item.id] = "Changed"
    report.finish(outcome)
    #expect(report.summary.contains("не выполнена"))
    outcome.uncertain.insert(item.id)
    report.finish(outcome)
    #expect(report.summary.contains("Требует проверки"))
}

@MainActor
@Test func fullUninstallDoesNotSilentlySkipLockedComponents() throws {
    let model = isolatedModel()
    model.page = .applications
    let app = Application(url: URL(filePath: "/Applications/Sample.app"), name: "Sample", bundleName: nil,
                          bundleID: "test.sample", version: "1")
    model.current = app
    let folder = app.url.deletingLastPathComponent().appending(path: "Sample")
    let identity = try Trash().identity(URL.homeDirectory)
    model.findings.items = [
        Candidate(title: "Sample.app", subtitle: "", icon: "", bytes: 42, risk: .data,
                  operation: .trash(app.url, identity)),
        Candidate(title: "Application Support", subtitle: "", icon: "", bytes: 400, risk: .possible,
                  operation: .trash(folder, identity), blockedReason: "Используется")
    ]
    model.selectAllComponents()
    #expect(model.selected.isEmpty && !model.canSelectAllComponents)
    model.findings.items[1].blockedReason = nil
    model.selectAllComponents()
    #expect(model.chosen.count == 2)
    model.updateRunningApps([app.bundleID])
    model.selectAllComponents()
    #expect(model.selected.isEmpty && !model.canSelectAllComponents)
    model.updateRunningApps([])
    model.changeRule(.path(folder.path))
    model.selectAllComponents()
    #expect(model.selected.isEmpty && !model.canSelectAllComponents)
}

@MainActor
@Test func partialUninstallRequiresExplicitAvailableSelection() throws {
    let model = isolatedModel()
    model.page = .applications
    let app = Application(url: URL(filePath: "/Applications/Sample.app"), name: "Sample", bundleName: nil,
                          bundleID: "test.sample", version: "1")
    model.current = app
    let identity = try Trash().identity(URL.homeDirectory)
    let cache = URL(filePath: "/Library/Caches/Sample")
    let profile = URL(filePath: "/Library/Caches/test.sample")
    model.findings.items = [
        Candidate(title: "Sample.app", subtitle: "", icon: "", bytes: 42, risk: .data,
                  operation: .trash(app.url, identity), includeWithApp: true),
        Candidate(title: "Named cache", subtitle: "", icon: "", bytes: 400, risk: .possible,
                  operation: .trash(cache, identity), includeWithApp: true),
        Candidate(title: "Profile", subtitle: "", icon: "", bytes: 300, risk: .review,
                  operation: .trash(profile, identity), blockedReason: "Профиль")
    ]
    model.selectAllComponents()
    #expect(model.selected.isEmpty && !model.canSelectAllComponents)
    model.selectAllComponents(availableOnly: true)
    #expect(model.selected == [app.id, cache.path])
    model.updateRunningApps([app.bundleID])
    model.selectAllComponents(availableOnly: true)
    #expect(model.selected.isEmpty)
    model.updateRunningApps([])
    model.changeRule(.path(app.id))
    model.selectAllComponents(availableOnly: true)
    #expect(model.selected.isEmpty)
}

@MainActor
@Test func externalQuitRefreshesCurrentComponentsAndCanBeCancelled() {
    let model = isolatedModel()
    model.page = .applications
    let app = Application(url: URL(filePath: "/Applications/Example.app"), name: "Example",
                          bundleName: nil, bundleID: "test.example", version: "1")
    model.current = app
    model.updateRunningApps([app.bundleID])
    model.refreshRunningApps([])
    #expect(!model.currentRunning && model.waitingForExit && model.busy)
    #expect(!model.canSelectAllComponents && model.selected.isEmpty)
    model.stop()
    #expect(!model.busy && model.current == nil)
}

@MainActor
@Test func profileAndCacheSelectionNeverCountNestedPathsTwice() throws {
    let model = isolatedModel()
    model.page = .applications
    let app = Application(url: URL(filePath: "/Applications/Example.app"), name: "Example", bundleName: nil,
                          bundleID: "test.example", version: "1")
    model.current = app
    let identity = try Trash().identity(URL.homeDirectory)
    let root = URL.homeDirectory.appending(path: "Library/Caches/test.example")
    let media = root.appending(path: "Data")
    model.findings.items = [
        Candidate(title: "Example", subtitle: "", icon: "", bytes: 42, risk: .data,
                  operation: .trash(app.url, identity), includeWithApp: true),
        Candidate(title: "Profile", subtitle: "", icon: "", bytes: 400, risk: .data,
                  operation: .trash(root, identity), includesProfile: true),
        Candidate(title: "Cache", subtitle: "", icon: "", bytes: 300, risk: .cache,
                  operation: .trash(media, identity), profileRoot: root, includeWithApp: true)
    ]
    model.selectBundle(app)
    model.toggle(media.path)
    #expect(model.selected == [app.id, media.path])
    model.toggle(root.path)
    #expect(model.selected == [app.id, root.path])
    model.toggle(media.path)
    #expect(model.chosen.total == 442)
    model.toggle(app.id)
    model.toggle(root.path)
    #expect(model.selected.isEmpty)
    model.selectVisible(where: \.includeWithApp)
    #expect(model.selected == [app.id, media.path])
    model.selectAllComponents()
    #expect(model.selected == [app.id, root.path])
    model.changeRule(.path(root.appending(path: "Cookies").path))
    model.selectAllComponents(availableOnly: true)
    #expect(model.selected == [app.id, media.path])
    model.changeRule(.path(media.path))
    model.selectVisible(where: \.includeWithApp)
    #expect(model.selected == [app.id])
}

@Test func unchangedFilesExplainFailureInlineButPartialMovesStillOpenReport() {
    let items = ["first", "second"].map { name in
        Candidate(title: name, subtitle: "", icon: "", bytes: 42, risk: .data,
                  operation: .trash(URL(filePath: "/" + name), Identity(device: 1, inode: 1, created: 1, nanos: 1)))
    }
    var report = CleanupReport(items, title: "Test")
    var outcome = Outcome(failure: "No access")
    outcome.errors[items[1].id] = "No access"
    report.finish(outcome)
    #expect(!report.success && !report.requiresReview && report.inlineFailure == "No access")
    outcome.uncertain.insert(items[1].id)
    report.finish(outcome)
    #expect(report.requiresReview && report.inlineFailure == nil)
    outcome.uncertain = []
    outcome.completedIDs.insert(items[0].id)
    report.finish(outcome)
    #expect(report.requiresReview && report.inlineFailure == nil)
}
