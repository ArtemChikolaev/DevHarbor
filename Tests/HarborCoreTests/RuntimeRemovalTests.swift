import Foundation
import Testing
@testable import HarborCore

private struct RuntimeCLI: CommandRunning {
    static let uuid = "77777777-1111-2222-3333-0123456789AB"
    static let device = "12345678-1111-2222-3333-0123456789AB"
    var id = uuid
    var deviceID = device
    var state = "Shutdown"
    var deletable = true
    var readable = true
    var build = "22D8075"
    var duplicate = false
    var marker: URL?
    var pending = false

    func run(_ tool: Tool, _ args: [String]) throws -> Data {
        #expect(tool == .simulator)
        switch args {
        case ["list", "devices", "-j"]:
            guard readable else { throw HarborError("Device list unavailable") }
            return Data(#"{"devices":{"iOS-18-3":[{"udid":"\#(deviceID)","name":"Phone","state":"\#(state)","dataPathSize":77}]}}"#.utf8)
        case ["list", "runtimes", "-j"]:
            return Data(#"{"runtimes":[{"identifier":"iOS-18-3","name":"iOS 18.3.1","buildversion":"\#(build)","isAvailable":true}]}"#.utf8)
        case ["runtime", "list", "-j"]:
            if let marker, FileManager.default.fileExists(atPath: marker.path), !pending { return Data("{}".utf8) }
            func entry(_ key: String) -> String {
                #""\#(key)":{"identifier":"\#(key)","runtimeIdentifier":"iOS-18-3","path":"/Images/test.dmg","state":"Ready","build":"\#(build)","sizeBytes":1234,"deletable":\#(deletable)}"#
            }
            return Data(("{" + entry(id) + (duplicate ? "," + entry(UUID().uuidString) : "") + "}").utf8)
        case ["runtime", "delete", Self.uuid]:
            guard let marker else {
                Issue.record("Unexpected deletion")
                throw HarborError("Unexpected deletion")
            }
            try Data().write(to: marker, options: .withoutOverwriting)
            return Data()
        default:
            Issue.record("Unexpected command \(args)")
            throw HarborError("Unexpected command")
        }
    }

    func candidate() throws -> Candidate {
        try #require(Resources(cli: self).runtimeReport().groups.first?.removal)
    }
}

@Test func runtimeDeletesOneImageAndChecksOutcome() async throws {
    let box = try Sandbox()
    for pending in [false, true] {
        let marker = box.home.appending(path: UUID().uuidString)
        let cli = RuntimeCLI(marker: marker, pending: pending)
        let item = try cli.candidate()
        #expect(item.bytes == 1234 && item.risk == .permanent && !item.safeForJunkSelection)
        let outcome = await Cleanup(resources: Resources(cli: cli, runtimeCheckDelays: [])).perform([item])
        #expect(FileManager.default.fileExists(atPath: marker.path))
        #expect(outcome.uncertain.contains(item.id) == pending)
        #expect(outcome.completedIDs.contains(item.id) != pending)
        #expect(outcome.receipts.count == (pending ? 0 : 1))
    }
}

@Test func runtimeRefusesChangedOrIncompleteState() async throws {
    let item = try RuntimeCLI().candidate()
    for cli in [RuntimeCLI(state: "Booted"), RuntimeCLI(state: "Booting"), RuntimeCLI(deletable: false),
                RuntimeCLI(id: "all"), RuntimeCLI(readable: false), RuntimeCLI(duplicate: true),
                RuntimeCLI(id: UUID().uuidString), RuntimeCLI(build: "other"), RuntimeCLI(deviceID: UUID().uuidString)] {
        let outcome = await Cleanup(resources: Resources(cli: cli, runtimeCheckDelays: [])).perform([item])
        #expect(outcome.completedIDs.isEmpty && outcome.uncertain.isEmpty && outcome.errors[item.id] != nil)
    }
}

@Test func runtimeRespectsExclusionsAndCannotJoinBatch() async throws {
    let item = try RuntimeCLI().candidate()
    let cleanup = Cleanup(resources: Resources(cli: RuntimeCLI()))
    for rule in [Exclusion.resource(RuntimeCLI.device), .resource(item.id), .path("/Images")] {
        let outcome = await cleanup.perform([item], exclusions: ExclusionPolicy([rule]))
        #expect(outcome.completedIDs.isEmpty && !outcome.failures.isEmpty && outcome.errors.isEmpty)
    }
    let second = try RuntimeCLI(id: UUID().uuidString).candidate()
    let outcome = await cleanup.perform([item, second])
    #expect(outcome.completedIDs.isEmpty && !outcome.failures.isEmpty && outcome.errors.isEmpty)
}

private struct DelayedRuntimeCLI: CommandRunning {
    let marker: URL
    func run(_ tool: Tool, _ args: [String]) throws -> Data {
        if args == ["runtime", "list", "-j"], let state = try? Data(contentsOf: marker) {
            try Data(count: state.count + 1).write(to: marker)
            switch state.count {
            case 0: break // stale list
            case 1: throw HarborError("Xcode busy")
            case 2: return Data(#"{"BBBBBBBB-1111-2222-3333-0123456789AB":{"identifier":"BBBBBBBB-1111-2222-3333-0123456789AB"}}"#.utf8)
            default: return Data("{}".utf8)
            }
        }
        // A second delete would fail because the marker already exists.
        return try RuntimeCLI(marker: marker, pending: true).run(tool, args)
    }
}

@Test func runtimeWaitsThroughStaleFailedAndIncompleteReadsWithoutRetryingDelete() async throws {
    let box = try Sandbox()
    let marker = box.home.appending(path: "request")
    let resources = Resources(cli: DelayedRuntimeCLI(marker: marker), runtimeCheckDelays: [.zero, .zero, .zero],
                              assetRoot: box.home)
    let item = try RuntimeCLI().candidate()
    let result = await Cleanup(resources: resources).perform([item])
    #expect(result.completedIDs == [item.id])
    #expect(result.failures.isEmpty && result.receipts.count == 1)
    #expect(try Data(contentsOf: marker).count == 4)
}

private struct MissingRuntimeCLI: CommandRunning {
    func run(_ tool: Tool, _ args: [String]) throws -> Data {
        switch args {
        case ["runtime", "list", "-j"]: return Data("{}".utf8)
        case ["list", "runtimes", "-j"]: return Data(#"{"runtimes":[]}"#.utf8)
        case ["list", "devices", "-j"]:
            return Data(#"{"devices":{"iOS-18-3":[{"udid":"\#(RuntimeCLI.device)","name":"Phone","state":"Shutdown","dataPathSize":77,"isAvailable":false,"availabilityError":"runtime profile not found"}]}}"#.utf8)
        default:
            Issue.record("Unexpected write \(args)")
            throw HarborError("Unexpected CLI")
        }
    }
}

private func asset(in box: Sandbox, build: String) throws -> URL {
    let base = "\(build).asset/"
    let dmg = try box.file(base + "AssetData/runtime.dmg")
    let props = ["MobileAssetProperties": ["Build": build, "SimulatorVersion": "18.3.1"]]
    try PropertyListSerialization.data(fromPropertyList: props, format: .binary, options: 0)
        .write(to: box.home.appending(path: base + "Info.plist"))
    return dmg
}

@Test func retainedDMGsAreReadOnlyDeduplicatedAndSeparateFromInstalledImages() throws {
    let box = try Sandbox()
    let file = try asset(in: box, build: "other")
    let active = try asset(in: box, build: "22D8075")
    let dir = file.deletingLastPathComponent()
    try FileManager.default.linkItem(at: file, to: dir.appending(path: "clone.dmg"))
    try FileManager.default.createSymbolicLink(at: dir.appending(path: "link.dmg"), withDestinationURL: active)
    var info = stat()
    try #require(lstat(file.path, &info) == 0)
    let report = try Resources(cli: RuntimeCLI(), assetRoot: box.home).runtimeReport()
    #expect(report.assets.map(\.build) == ["other"])
    #expect(report.assetBytes == info.st_blocks * 512 && report.bytes == 1234)
    #expect(report.groups.compactMap(\.removal).count == 1)
    let partial = try Resources(cli: RuntimeCLI(id: "bad"), assetRoot: box.home).runtimeReport()
    #expect(partial.assets.isEmpty && partial.registeredIDs == nil)
}

@Test func legacyPendingReportConfirmsOnceAndPreservesOriginalDiskMeasurement() throws {
    let box = try Sandbox()
    _ = try asset(in: box, build: "22D8075")
    let journal = Journal(directory: box.home)
    var report = CleanupReport([try RuntimeCLI().candidate()], title: "Xcode")
    let reason = "Xcode пока не подтвердил удаление среды. Позже обновите список."
    report.runtimeProfile = nil
    report.runtimeBuild = nil
    report.finished = true
    report.rows[0].reason = reason
    report.issues = [report.rows[0].title + " • " + reason]
    report.freeDelta = 123
    try journal.saveReport(report)
    for cli in [RuntimeCLI(), RuntimeCLI(readable: false), RuntimeCLI(id: UUID().uuidString), RuntimeCLI(id: "bad")] {
        let resources = Resources(cli: cli, assetRoot: box.home)
        let before = try journal.reports(history: [], refreshingWith: resources)
        #expect(before.first?.pendingRuntime == true)
    }
    let missing = Resources(cli: MissingRuntimeCLI(), assetRoot: box.home)
    let after = try #require(journal.reports(history: [], refreshingWith: missing).first)
    #expect(after.success && after.freeDelta == 123 && after.date == report.date)
    #expect(after.remainingDevices == 1 && after.remainingDeviceBytes == 77)
    #expect((after.retainedAssetBytes ?? 0) > 0 && after.runtimeBuild == "22D8075")
    #expect(after.confirmedRuntimeRecord?.batchID == report.id)
    let saved = try #require(journal.reports(history: []).first)
    #expect(saved.runtimeCheckedAt == after.runtimeCheckedAt && saved.success)
    #expect(try journal.confirmRuntime(id: report.id, using: missing.runtimeReport()) == nil)
}

@Test func laterChecksDoNotRewriteUnrelatedFailures() throws {
    let box = try Sandbox()
    let snapshot = try Resources(cli: MissingRuntimeCLI(), assetRoot: box.home).runtimeReport()
    var report = CleanupReport([try RuntimeCLI().candidate()], title: "Xcode")
    report.finished = true
    report.rows[0].reason = "Permission denied"
    let ignored = report.updateRuntime(snapshot)
    #expect(!ignored)
    report.rows[0].reason = CleanupReport.waitingForRuntime
    report.issues = ["Ошибка сохранения истории"]
    let updated = report.updateRuntime(snapshot)
    #expect(updated)
    #expect(report.issues == ["Ошибка сохранения истории"] && !report.success)
}

@Test func missingDeviceCannotBeDeletedAfterRuntimeReinstallation() async throws {
    let box = try Sandbox()
    let before = Resources(cli: MissingRuntimeCLI(), home: box.home)
    let item = try #require(before.simulators(includingActive: true).items.first)
    #expect(item.missingRuntime)
    let restored = Resources(cli: RuntimeCLI(), home: box.home)
    let result = await Cleanup(resources: restored).perform([item])
    #expect(result.completedIDs.isEmpty && result.uncertain.isEmpty && result.errors[item.id] != nil)
}
