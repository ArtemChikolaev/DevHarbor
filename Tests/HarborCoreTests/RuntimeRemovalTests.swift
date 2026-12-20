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
        let outcome = await Cleanup(resources: Resources(cli: cli)).perform([item])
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
        let outcome = await Cleanup(resources: Resources(cli: cli)).perform([item])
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
