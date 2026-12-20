import Foundation
import Testing
@testable import HarborCore

private func age(_ file: URL, days: Int) throws {
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: Double(days) * -86400)],
                                          ofItemAtPath: file.path)
}

private extension Sandbox {
    var junk: JunkFinder { JunkFinder(home: home, temporary: [home.appending(path: "tmp")]) }
}

@Test func temporaryScanSkipsOpenFilesAndRechecksBeforeRemoval() throws {
    let box = try Sandbox()
    let old = try box.file("tmp/session.tmp")
    try age(old, days: 10)
    let recent = try box.file("tmp/recent.tmp")
    let other = try box.file("tmp/document.pdf")
    try age(other, days: 100)
    let link = box.home.appending(path: "tmp/linked.tmp")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: other)
    let items = try box.junk.find(downloads: false, project: nil).items
    #expect(Set(items.map(\.id)) == [old.path, recent.path])
    #expect(items.filter(\.safeForJunkSelection).map(\.id) == [old.path])
    let fresh = try #require(items.first { $0.id == recent.path })
    #expect(fresh.risk == .review)
    try box.junk.revalidate(fresh)
    let item = try #require(items.first { $0.id == old.path })
    let handle = try FileHandle(forReadingFrom: old)
    #expect(try box.junk.find(downloads: false, project: nil).items.map(\.id) == [recent.path])
    #expect(throws: HarborError.self) { try box.junk.revalidate(item) }
    try handle.close()
    try age(old, days: 1)
    #expect(throws: HarborError.self) { try box.junk.revalidate(item) }
}

@Test func onlyKnownOldArtifactsAreOffered() throws {
    let box = try Sandbox()
    for path in ["Downloads/archive.zip", "Downloads/unfinished.crdownload", "Downloads/document.pdf",
                 "Library/Logs/DiagnosticReports/test.ips", "Library/Logs/app/debug.log.1.gz",
                 "Library/Logs/app/database.db", "Library/Mail/attachment.zip", ".Trash/saved.zip"] {
        try age(box.file(path), days: 101)
    }
    try age(box.file("Downloads/too-recent.dmg"), days: 40)
    let standard = try box.junk.find(downloads: false, project: nil).items
    #expect(Set(standard.compactMap(\.junk)) == [.logs, .reports])
    let all = try box.junk.find(downloads: true, project: nil).items
    #expect(all.count == 4)
    #expect(Set(all.compactMap(\.junk)) == [.logs, .reports, .partial, .downloads])
    #expect(all.filter { $0.risk == .disposable }.count == 2)
}

@Test func projectsRequireOldContentsAndManifestWhileCachesShowRecentChanges() throws {
    let box = try Sandbox()
    let project = box.home.appending(path: "projects")
    for folder in ["projects/one/node_modules", "projects/two/build", "projects/three/.build",
                   "Library/Caches/Example", "Library/Caches/com.apple.Test",
                   "Library/Developer/Xcode/DerivedData/Example"] {
        let filename = folder.hasSuffix("node_modules") ? ".package-lock.json" : (folder.hasSuffix(".build") ? "build.db" : "blob")
        let file = try box.file(folder + "/" + filename)
        try age(file, days: 40)
        try age(file.deletingLastPathComponent(), days: 40)
    }
    let fresh = try box.file("Library/Caches/Fresh/blob")
    try age(fresh.deletingLastPathComponent(), days: 40)
    try box.file("projects/one/package.json")
    try box.file("projects/three/Package.swift")
    let found = try box.junk.find(downloads: false, project: project).items
    #expect(found.count == 5)
    let recent = try #require(found.first { $0.title == "Fresh" })
    #expect(recent.risk == .review && recent.activity?.days(at: Date()) == 0)
    #expect(Set(found.compactMap(\.junk)) == [.projects, .caches, .derived])
    #expect(!found.contains { $0.title == "build" })
    let cache = try #require(found.first { $0.title == "Example" })
    try box.file("Library/Caches/Example/new")
    #expect(throws: HarborError.self) { try box.junk.revalidate(cache) }
    try FileManager.default.removeItem(at: project.appending(path: "one/package.json"))
    let output = try #require(found.first { $0.title == "node_modules" })
    #expect(throws: HarborError.self) { try box.junk.revalidate(output) }
}

@Test func junkDoesNotTraverseSymlinksOrDoubleCountFolders() throws {
    let box = try Sandbox()
    let file = try box.file("Downloads/old.zip")
    try age(file, days: 120)
    let temp = try box.file("tmp/test.tmp")
    try FileManager.default.linkItem(at: temp, to: box.home.appending(path: "tmp/hard.tmp"))
    try age(temp, days: 120)
    let alias = box.home.appending(path: "alias")
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: box.home)
    let result = try box.junk.find(downloads: false, project: alias)
    #expect(result.items.isEmpty && !result.notes.isEmpty)
}

@Test func packageCachesAreUniqueAndRecentLogsNeedReview() throws {
    let box = try Sandbox()
    try box.file("Library/Caches/pip/wheel")
    try box.file(".npm/_cacache/pkg")
    try box.file(".npm/token")
    try box.file("Library/Caches/JetBrains/history")
    try box.file("Library/Caches/Google/AndroidStudio/history")
    try box.file("Library/Caches/com.apple.Test/blob")
    try box.file("Library/Developer/Xcode/Archives/dsym")
    try box.file("Library/Developer/Xcode/DerivedData/demo/blob")
    try box.file("Library/Logs/app/debug.log")
    try age(box.file("Library/Logs/app/old.log"), days: 15)
    try box.file("projects/app/package.json")
    try box.file("projects/app/node_modules/.package-lock.json")
    let items = try box.junk.find(downloads: false, project: box.home.appending(path: "projects")).items
    #expect(items.count == 5)
    #expect(items.filter { $0.junk == .packages }.count == 2)
    #expect(items.filter { $0.junk == .derived }.count == 1)
    #expect(items.filter { $0.risk == .disposable }.map(\.title) == ["old.log"])
    #expect(Set(items.map(\.id)).count == items.count)
    let npm = try #require(items.first { $0.title.contains("npm") })
    try box.junk.revalidate(npm)
    try box.file(".npm/_cacache/extra")
    #expect(throws: HarborError.self) { try box.junk.revalidate(npm) }
}

@Test func openCachesRemainVisibleButCannotBeMoved() throws {
    let box = try Sandbox()
    let file = try box.file("Library/Caches/Example/file")
    let appCache = try #require(box.junk.find(downloads: false, project: nil).items.first)
    let handle = try FileHandle(forReadingFrom: file)
    defer { try? handle.close() }
    let busy = try #require(box.junk.find(downloads: false, project: nil).items.first)
    #expect(busy.blockedReason != nil && busy.id == appCache.id)
    #expect(throws: HarborError.self) { try box.junk.revalidate(appCache) }
}

@Test func dockerDiskIsInformationalAndUsesAllocatedBlocks() throws {
    let box = try Sandbox()
    let file = try box.file("Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw")
    let handle = try FileHandle(forWritingTo: file)
    try handle.truncate(atOffset: 1024 * 1024 * 1024)
    try handle.close()
    let result = try box.junk.find(downloads: false, project: nil)
    #expect(result.items.isEmpty)
    var info = stat()
    #expect(lstat(file.path, &info) == 0)
    #expect(result.dockerDiskBytes == info.st_blocks * 512)
}

@Test func safeJunkSelectionOnlyOffersLowRiskCachesAndOldLogs() throws {
    let box = try Sandbox()
    for path in ["Library/Caches/Old", "Library/Caches/Fresh", "Library/Developer/Xcode/DerivedData/Demo"] {
        let file = try box.file(path + "/data")
        try age(file.deletingLastPathComponent(), days: 12)
        if !path.contains("Fresh") { try age(file, days: 7) }
    }
    try box.file("Library/Caches/pip/file")
    try box.file(".gradle/caches/file")
    try box.file("Library/Logs/recent.log")
    try age(box.file("Library/Logs/old.log"), days: 14)
    try age(box.file("Downloads/partial.part"), days: 20)
    let items = try box.junk.find(downloads: true, project: nil).items
    #expect(items.count == 8)
    #expect(Set(items.filter(\.safeForJunkSelection).map(\.title)) == ["Python · pip", "old.log"])
}

@Test func freshWebCachesAreSeparateFromProfileAndRecheckedTogether() throws {
    let box = try Sandbox()
    let base = "Library/Caches/Example/Browser/"
    let cookie = try box.file(base + "Cookies")
    try box.file(base + "IndexedDB/records")
    try box.file(base + "Cache/Cache_Data/file")
    try box.file(base + "Code Cache/js/script")
    let items = try box.junk.find(downloads: false, project: nil).items
    #expect(Set(items.map(\.title)) == ["Example · Cache", "Example · Code Cache"])
    #expect(items.allSatisfy { $0.safeForJunkSelection })
    let http = try #require(items.first { $0.url?.lastPathComponent == "Cache" })
    let code = try #require(items.first { $0.url?.lastPathComponent == "Code Cache" })
    let handle = try FileHandle(forReadingFrom: cookie)
    #expect(throws: HarborError.self) { try box.junk.revalidate(http) }
    try handle.close()
    try box.junk.revalidate(http)
    let directory = try #require(http.url)
    try FileManager.default.moveItem(at: directory, to: box.home.appending(path: "moved"))
    try box.junk.revalidate(code)
    #expect(FileManager.default.fileExists(atPath: cookie.path))
}

@Test func autoSelectsOnlyRecognizedRecentCachesAndBuildProducts() throws {
    let box = try Sandbox()
    for path in ["Library/Caches/Network/Cache.db", "Library/Caches/Mixed/Cache.db",
                 "Library/Caches/Mixed/important", "Library/Caches/Web/WebKit/NetworkCache/blob",
                 "Library/Caches/Web/WebKit/LocalStorage/records", "Library/Caches/ClipboardApp/Clipboard/data",
                 "Library/Developer/Xcode/DerivedData/ModuleCache.noindex/cache",
                 "Library/Developer/Xcode/DerivedData/Project-abcdefghijklmnopqrstuvwxyzab/Build/file",
                 "Library/Developer/Xcode/DerivedData/Other-abcdefghijklmnopqrstuvwxyzab/Build/file",
                 "Library/Developer/Xcode/DerivedData/Other-abcdefghijklmnopqrstuvwxyzab/SourcePackages/file",
                 "Library/Developer/Xcode/DerivedData/Unknown/Build/file"] {
        try box.file(path)
    }
    let items = try box.junk.find(downloads: false, project: nil).items
    #expect(Set(items.filter(\.safeForJunkSelection).map(\.title)) ==
        ["Network", "Web · NetworkCache", "ModuleCache.noindex", "Project-abcdefghijklmnopqrstuvwxyzab",
         "Other-abcdefghijklmnopqrstuvwxyzab · Build"])
    #expect(!items.contains { $0.title == "Web" })
    #expect(items.filter { !$0.safeForJunkSelection }.count == 3)
    #expect(!items.contains { $0.title == "Other-abcdefghijklmnopqrstuvwxyzab" })
    for item in items where item.safeForJunkSelection { try box.junk.revalidate(item) }
}

@Test func ageDoesNotMakeClipboardOrInstalledBrowsersDisposable() throws {
    let box = try Sandbox()
    try box.file("Library/Caches/Example/Clipboard/document")
    try box.file("Library/Caches/ms-playwright/chromium-1/program")
    let items = try box.junk.find(downloads: false, project: nil, now: Date(timeIntervalSinceNow: 60 * 86400)).items
    #expect(items.count == 2 && items.allSatisfy { !$0.safeForJunkSelection })
}

@Test func clearingWebCacheDoesNotMakeRemainingProfileDisposable() throws {
    let box = try Sandbox()
    try box.file("Library/Caches/Example/WebKit/LocalStorage/document")
    try box.file("Library/Caches/Example/WebKit/NetworkCache/blob")
    let initial = try box.junk.find(downloads: false, project: nil).items
    let cache = try #require(initial.first?.url)
    #expect(cache.lastPathComponent == "NetworkCache")
    try FileManager.default.moveItem(at: cache, to: box.home.appending(path: "moved"))
    let later = try box.junk.find(downloads: false, project: nil, now: Date(timeIntervalSinceNow: 60 * 86400)).items
    #expect(later.count == 1 && later.first?.safeForJunkSelection == false)
}

@Test func numberedProfilesAndPartitionsOnlyOfferDisposableSubfolders() throws {
    let box = try Sandbox()
    for profile in ["Dia/User Data/Profile 3", "Codex/Default", "Codex/Default/Partitions/web", "Google/Chrome/Profile 1"] {
        try box.file("Library/Caches/" + profile + "/Cache/Cache_Data/data")
        try box.file("Library/Caches/" + profile + "/Code Cache/js/index")
        try box.file("Library/Caches/" + profile + "/Cookies")
    }
    try box.file("Library/Caches/Google/AndroidStudio/history")
    let items = try box.junk.find(downloads: false, project: nil).items
    #expect(items.count == 8)
    #expect(items.allSatisfy { $0.safeForJunkSelection && ["Cache", "Code Cache"].contains($0.url?.lastPathComponent) })
    let handle = try FileHandle(forReadingFrom: box.home.appending(path: "Library/Caches/Dia/User Data/Profile 3/Cookies"))
    defer { try? handle.close() }
    let busy = try box.junk.find(downloads: false, project: nil).items.filter { $0.title.hasPrefix("Dia") }
    #expect(busy.count == 2 && busy.allSatisfy { $0.blockedReason != nil })
    let item = try #require(items.first { $0.title.hasPrefix("Dia") })
    #expect(throws: HarborError.self) { try box.junk.revalidate(item) }
}

@Test func unknownCachesStayManualAndProtectedDataIsBlockedRegardlessOfAge() throws {
    let box = try Sandbox()
    for path in ["App.ShipIt/update/Data", "App/org.sparkle-project.Sparkle/Installation/installer",
                 "Gemini/Updates/file", "Ray/Clipboard/history", "ms-playwright/chromium/app",
                 "GeoServices/tiles", "Unknown/mixed", "Http/Cache.db"] {
        try box.file("Library/Caches/" + path)
    }
    try box.file(".cache/codex-runtimes/tool")
    for date in [Date(), Date(timeIntervalSinceNow: 100 * 86400)] {
        let items = try box.junk.find(downloads: false, project: nil, now: date).items
        #expect(items.count == 8)
        #expect(Set(items.filter { $0.blockedReason == nil }.map(\.title)) == ["Unknown", "Http"])
        #expect(items.filter(\.safeForJunkSelection).map(\.title) == ["Http"])
        for item in items where item.blockedReason != nil {
            #expect(throws: HarborError.self) { try box.junk.revalidate(item, now: date) }
        }
    }
}
