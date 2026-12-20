import Foundation
import Testing
@testable import HarborCore

private struct DeveloperCLI: CommandRunning {
    let output: @Sendable ([String]) throws -> String
    func run(_ tool: Tool, _ arguments: [String]) throws -> Data {
        Data(try output(arguments).utf8)
    }
}

@Test func runtimeBuildsKeepDevicesSeparateFromImages() throws {
    let running = UUID(), stopped = UUID()
    let cli = DeveloperCLI { args in
        if args == ["list","devices","-j"] {
            return #"{"devices":{"iOS-18-3":[{"udid":"\#(running)","name":"Phone","state":"Booted","dataPathSize":10},{"udid":"\#(stopped)","name":"Phone","state":"Shutdown","dataPathSize":22}]}}"#
        }
        if args == ["list","runtimes","-j"] {
            return #"{"runtimes":[{"identifier":"iOS-18-3","name":"iOS 18.3.1","buildversion":"B","isAvailable":true}]}"#
        }
        return #"{"one":{"runtimeIdentifier":"iOS-18-3","build":"A","sizeBytes":100},"two":{"runtimeIdentifier":"iOS-18-3","build":"B","sizeBytes":200,"state":"Ready"}}"#
    }
    let report = try Resources(cli: cli).runtimeReport()
    #expect(report.bytes == 300)
    #expect(report.groups.first { $0.build == "A" }?.devices.isEmpty == true)
    let group = try #require(report.groups.first { $0.build == "B" })
    #expect(group.name == "iOS 18.3.1" && group.bytes == 200)
    #expect(group.devices.count == 2)
    #expect(group.devices.first { $0.id == running.uuidString }?.blockedReason != nil)
    #expect(group.devices.allSatisfy { !$0.isStaleDevice() })
}

@Test func missingSimctlRuntimeCommandKeepsDevicesVisible() throws {
    let cli = DeveloperCLI { args in
        if args == ["list","devices","-j"] {
            return #"{"devices":{"iOS-18-1":[{"udid":"\#(UUID())","name":"Phone","state":"Shutdown"}]}}"#
        }
        throw HarborError("Unsupported")
    }
    let report = try Resources(cli: cli).runtimeReport()
    #expect(report.notes.count == 2)
    #expect(report.groups.first?.devices.count == 1)
    #expect(report.groups.first?.bytes == nil)
}

@Test func archivesShowMetadataAndNeverOfferTheParent() throws {
    let box = try Sandbox()
    let root = "Library/Developer/Xcode/Archives/"
    let dir = root + "2025-01-02/Example.xcarchive/"
    let plist = try box.file(dir + "Info.plist")
    let info: [String: Any] = ["Name": "Demo", "ApplicationProperties": ["CFBundleShortVersionString": "1.2", "CFBundleVersion": "23"]]
    try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0).write(to: plist)
    try box.file(dir + "dSYMs/File.dSYM/data")
    try box.file(root + "malformed.xcarchive/Info.plist")
    try box.file(root + "Other/ignored.txt")
    try box.file("Library/Developer/Xcode/watchOS DeviceSupport/11.2 (22S123)/Symbols")
    try box.file("Library/Developer/Xcode/iOS DeviceSupport/unknown/secret")
    let items = try box.inventory.caches().items
    #expect(items.count == 2 && items.allSatisfy { $0.risk == .data })
    let archive = try #require(items.first { $0.xcodeKind == .archive })
    #expect(archive.title == "Demo • 1.2 (23)" && archive.subtitle.contains("dSYM"))
    #expect(items.contains { $0.cacheGroup == "DeviceSupport · watchOS 11.2" })
    let folder = try #require(archive.url)
    #expect(box.inventory.isCache(folder))
    #expect(!box.inventory.isCache(folder.deletingLastPathComponent()))
    try box.file(dir + "new", size: 131072)
    #expect(throws: HarborError.self) { try box.inventory.checkContents(archive, at: folder, open: OpenFiles()) }
}

@Test func numberedAndroidToolsPreferLatestAndExcludeNonVersions() throws {
    let box = try Sandbox()
    for name in ["9.0", "11.1", "preview"] {
        let path = try box.file("cmdline-tools/\(name)/bin/sdkmanager")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.path)
    }
    #expect(try LocalCommands.androidTool("sdkmanager", sdk: box.home).path.contains("/11.1/"))
    #expect(throws: HarborError.self) { try LocalCommands.androidTool("avdmanager", sdk: box.home) }
    let latest = try box.file("cmdline-tools/latest/bin/sdkmanager")
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: latest.path)
    #expect(try LocalCommands.androidTool("sdkmanager", sdk: box.home).path == latest.path)
}

@Test func dockerGroupsTagsBlocksContainersAndReportsBuildCache() throws {
    let a = "sha256:" + String(repeating: "a", count: 64)
    let b = "sha256:" + String(repeating: "b", count: 64)
    let cli = DeveloperCLI { args in
        if args.starts(with: ["image", "ls"]) {
            return """
            {"ID":"\(a)","Repository":"demo","Tag":"latest","Size":"24MB"}
            {"ID":"\(a)","Repository":"demo","Tag":"v1","Size":"24MB"}
            {"ID":"\(b)","Repository":"db","Tag":"v2","Size":"40MB"}
            """
        }
        guard args.starts(with: ["system","df"]) else { Issue.record("Unexpected command"); return "" }
        if !args.contains("-v") { return #"{"Type":"Build Cache","Size":"1GB"}"# }
        return #"{"Images":[{"ID":"\#(a)","Containers":"0","SharedSize":"4MB","UniqueSize":"20MB"},{"ID":"\#(b)","Containers":"3","SharedSize":"4MB","UniqueSize":"36MB"}]}"#
    }
    let engine = Resources(cli: cli)
    let found = try engine.docker()
    #expect(found.buildCacheSize == "1GB")
    #expect(found.items.count == 2)
    #expect(found.items.first { $0.id == a }?.dockerInfo?.tags == 2)
    #expect(found.items.first { $0.id == b }?.dockerInfo?.containers == 3)
    for item in found.items {
        #expect(item.blockedReason != nil)
        #expect(throws: HarborError.self) { try engine.delete(item) }
    }
}

@Test func dockerRechecksContainerUsageAndFailsClosedOnUnknownIDs() throws {
    let box = try Sandbox()
    let marker = box.home.appending(path: "used")
    let id = "sha256:" + String(repeating: "e", count: 64)
    let cli = DeveloperCLI { args in
        if args.starts(with: ["image", "ls"]) {
            return #"{"ID":"\#(id)","Repository":"qa","Tag":"local","Size":"2GB"}"#
        }
        guard args.starts(with: ["system","df"]) else { Issue.record("Unexpected command"); return "" }
        let count = FileManager.default.fileExists(atPath: marker.path) ? "1" : "0"
        return #"{"Images":[{"ID":"\#(id)","Containers":"\#(count)","SharedSize":"1GB","UniqueSize":"1GB"}]}"#
    }
    let resources = Resources(cli: cli)
    let item = try #require(resources.docker().items.first)
    #expect(item.blockedReason == nil)
    try Data().write(to: marker)
    #expect(throws: HarborError.self) { try resources.delete(item) }
    let usage = DockerUsage(Images: [.init(ID: String(id.prefix(19)), SharedSize: "2GB", UniqueSize: "0B", Containers: "0")])
    #expect(usage.info(for: id, tags: 1) == nil)
}
