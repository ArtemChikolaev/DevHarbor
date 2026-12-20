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
    try box.file("tmp/recent.tmp")
    let other = try box.file("tmp/document.pdf")
    try age(other, days: 100)
    let link = box.home.appending(path: "tmp/linked.tmp")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: other)
    let items = try box.junk.find(downloads: false, project: nil).items
    #expect(items.map(\.id) == [old.path])
    let item = try #require(items.first)
    let handle = try FileHandle(forReadingFrom: old)
    #expect(try box.junk.find(downloads: false, project: nil).items.isEmpty)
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

@Test func foldersRequireOldContentsAndProjectManifest() throws {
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
    #expect(found.count == 4)
    #expect(Set(found.compactMap(\.junk)) == [.projects, .caches, .derived])
    #expect(!found.contains { $0.title == "build" })
    let cache = try #require(found.first { $0.junk == .caches })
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
