import Foundation
import Testing
@testable import HarborCore

private struct FakeCLI: CommandRunning {
    let response: @Sendable (Tool, [String]) throws -> String
    func run(_ tool: Tool, _ arguments: [String]) throws -> Data {
        try Data(response(tool, arguments).utf8)
    }
}

@Test func dockerGroupsTagsAndUsesCompleteIdentifierWithoutForce() async throws {
    let id = "sha256:" + String(repeating: "b", count: 64)
    let mock = FakeCLI { tool, args in
        #expect(tool == .docker)
        if args == ["image", "ls", "--no-trunc", "--format", "{{json .}}"] {
            return """
            {"ID":"\(id)","Repository":"demo","Tag":"latest","Size":"24MB","CreatedAt":"2020-03-03 15:43:02 +0000 UTC"}
            {"ID":"\(id)","Repository":"demo","Tag":"v1","Size":"24MB"}
            {"ID":"--force","Repository":"bad","Tag":"test","Size":"1GB"}
            """
        }
        #expect(args == ["image", "rm", "--no-prune", id])
        return ""
    }
    let resources = Resources(cli: mock)
    let images = try resources.docker().items
    #expect(images.count == 1)
    #expect(images.first?.activity?.source == .created)
    #expect(images.first?.title == "demo:latest, demo:v1")
    let result = await Cleanup(resources: resources).perform(images)
    #expect(result.receipts.count == 1)
    #expect(result.receipts.first?.trashed == nil)
}

@Test func refusesStaleDockerSelection() async {
    let mock = FakeCLI { _, args in
        #expect(args.starts(with: ["image", "ls"]))
        return ""
    }
    let item = Candidate(title: "Gone", subtitle: "", icon: "", bytes: nil, risk: .permanent, operation: .image("all"))
    let result = await Cleanup(resources: Resources(cli: mock)).perform([item])
    #expect(result.receipts.isEmpty)
    #expect(result.failures.count == 1)
}

@Test func excludesBootedDevicesAndRechecksShutdown() async throws {
    let id = UUID()
    let booted = UUID()
    let cli = FakeCLI { tool, args in
        if tool == .android { return "" }
        if args == ["list", "devices", "-j"] {
            return """
            {"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-26-5":[
            {"name":"Phone","state":"Shutdown","udid":"\(id)","dataPathSize":456,"lastBootedAt":"2022-03-01T04:05:06.010Z"},
            {"name":"Active","state":"Booted","udid":"\(booted)"}
            ]}}
            """
        }
        #expect(args == ["delete", id.uuidString])
        return ""
    }
    let resources = Resources(cli: cli)
    let items = try resources.simulators().items
    #expect(items.map(\.id) == [id.uuidString])
    #expect(items.first?.subtitle == "iOS 26.5")
    #expect(items.first?.activity?.source == .launch)
    #expect(items.first?.isStaleDevice() == true)
    #expect(await Cleanup(resources: resources).perform(items).receipts.count == 1)
    let stale = Candidate(title: "Active", subtitle: "", icon: "", bytes: nil,
                          risk: .permanent, operation: .simulator(booted))
    #expect(throws: HarborError.self) { try resources.delete(stale) }
}

@Test func androidRejectsUnexpectedPathsAndLocks() throws {
    let box = try Sandbox()
    let base = ".android/avd/"
    try box.file(base + "Example.avd/data")
    let config = try box.file(base + "Example.ini")
    let directory = box.home.appending(path: base + "Example.avd")
    try "path=\(directory.path)\n".write(to: config, atomically: true, encoding: .utf8)
    let cli = FakeCLI { tool, args in
        if tool == .sdk { return "" }
        if args == ["list", "avd", "-c"] { return "Example\n../oops\n-bad\n" }
        #expect(args == ["delete", "avd", "-n", "Example"])
        return ""
    }
    let resources = Resources(cli: cli, home: box.home)
    let item = try #require(resources.android().items.first)
    try resources.delete(item)
    try box.file(base + "Example.avd/device.lock")
    #expect(try resources.android().items.first?.blockedReason != nil)
    #expect(throws: HarborError.self) { try resources.delete(item) }
    try FileManager.default.removeItem(at: directory.appending(path: "device.lock"))
    try "path=/other\n".write(to: config, atomically: true, encoding: .utf8)
    #expect(try resources.android().items.isEmpty)
}

@Test func unavailableDoesNotImplyMissingRuntime() throws {
    let mock = FakeCLI { tool, _ in
        if tool == .android { return "" }
        return """
        {"devices":{"iOS-26-5":[
        {"name":"Missing","state":"Shutdown","udid":"\(UUID())","isAvailable":false,"availabilityError":"runtime profile not found using System match policy"},
        {"name":"Other","state":"Shutdown","udid":"\(UUID())","isAvailable":false,"availabilityError":"Incompatible device"}
        ]}}
        """
    }
    let items = try Resources(cli: mock).simulators().items
    #expect(items.filter(\.missingRuntime).map(\.title) == ["Missing"])
    #expect(items.filter { $0.blockedReason != nil }.map(\.title) == ["Other"])
    #expect(!items.contains { $0.isStaleDevice() })
}

@Test func changedAVDConfigurationBlocksDelete() throws {
    let box = try Sandbox()
    let base = ".android/avd/"
    try box.file(base + "Example.avd/bootcompleted.ini")
    let file = try box.file(base + "Example.ini")
    let config = "path=\(box.home.path)/\(base)Example.avd\n"
    try config.write(to: file, atomically: true, encoding: .utf8)
    let mock = FakeCLI { tool, args in
        if tool == .sdk { return "" }
        #expect(args == ["list", "avd", "-c"])
        return "Example\n"
    }
    let engine = Resources(cli: mock, home: box.home)
    let item = try #require(engine.android().items.first)
    try config.write(to: file, atomically: true, encoding: .utf8)
    #expect(throws: HarborError.self) { try engine.delete(item) }
}

@Test func androidChecksEveryImageReferenceAgainBeforeUninstall() throws {
    let box = try Sandbox()
    let path = "system-images/android-34/google_apis/arm64-v8a"
    let id = path.replacingOccurrences(of: "/", with: ";")
    try box.file("Library/Android/sdk/" + path + "/package.xml")
    let cli = FakeCLI { tool, args in
        if tool == .android {
            #expect(args == ["list", "avd", "-c"])
            return ""
        }
        #expect(tool == .sdk && args == ["--list_installed"])
        return "\(id) | 13 | image | \(path)"
    }
    let engine = Resources(cli: cli, home: box.home)
    let available = try #require(engine.android().items.first)
    #expect(available.blockedReason == nil && !available.isStaleDevice())
    let ini = try box.file(".android/avd/Phone.ini")
    try "path=\(box.home.path)/.android/avd/Phone.avd\n".write(to: ini, atomically: true, encoding: .utf8)
    #expect(try engine.android().items.first?.blockedReason != nil)
    let config = try box.file(".android/avd/Phone.avd/config.ini")
    try "image.sysdir.1 = \(path)/\n".write(to: config, atomically: true, encoding: .utf8)
    let used = try #require(engine.android().items.first)
    #expect(used.blockedReason != nil && used.subtitle.contains("Phone"))
    #expect(throws: HarborError.self) { try engine.delete(available) }
}

@Test func androidAllowsOnlyExactSDKPackagesAndRejectsReplacement() throws {
    let box = try Sandbox()
    let manifest = try box.file("Library/Android/sdk/ndk/28.1/package.xml")
    let cli = FakeCLI { tool, args in
        if tool == .android { return "" }
        #expect(tool == .sdk)
        if args == ["--list_installed"] {
            return """
            ndk;28.1 | 28.1 | NDK | ndk/28.1
            ndk;28.1 | 28.1 | NDK | ndk/28.1
            ndk;.. | 1 | unsupported | ndk/..
            platforms;android-39 | 1 | mismatched | ndk/28.1
            platform-tools | 1 | protected | platform-tools
            """
        }
        #expect(args == ["--uninstall", "ndk;28.1"])
        try FileManager.default.removeItem(at: manifest)
        return ""
    }
    let engine = Resources(cli: cli, home: box.home)
    let items = try engine.android().items
    #expect(items.map(\.id) == ["sdk:ndk;28.1"])
    let old = try #require(items.first)
    try Data("changed".utf8).write(to: manifest, options: .atomic)
    #expect(throws: HarborError.self) { try engine.delete(old) }
    let updated = try #require(engine.android().items.first)
    try engine.delete(updated)
    #expect(!FileManager.default.fileExists(atPath: manifest.path))
}

@Test func appleTabNeverCallsAndroidTools() throws {
    let engine = Resources(cli: FakeCLI { tool, _ in
        #expect(tool == .simulator)
        return #"{"devices":{}}"#
    })
    #expect(try engine.simulators().items.isEmpty)
}
