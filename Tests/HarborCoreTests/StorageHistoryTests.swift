import Foundation
import Testing
@testable import HarborCore

private let day = Date(timeIntervalSinceReferenceDate: 750_000_000)

private func snapshot(_ values: [String: Int64], days: Int = 0, root: String = "/test",
                      skipped: Int = 0) -> StorageSnapshot {
    var scan = Scan()
    scan.children = values.map {
        Entry(url: URL(filePath: root + "/" + $0.key), bytes: $0.value, folder: $0.key.hasSuffix(".folder"))
    }.sorted { $0.bytes > $1.bytes }
    scan.largest = Array(scan.children.filter { !$0.folder }.prefix(50))
    scan.skipped = skipped
    scan.bytes = values.values.reduce(0, +)
    return StorageSnapshot(root: URL(filePath: root), scan: scan,
                           date: day.addingTimeInterval(Double(days) * 86400))
}

@Test func storageComparisonRequiresSameRootAndChronology() {
    let old = snapshot(["project.folder": 100, "removed": 3, "shrunk": 24, "constant": 1])
    let now = snapshot(["project.folder": 180, "shrunk": 20, "added": 10, "constant": 1], days: 1)
    let rows = now.changes(since: old, files: false)
    #expect(rows.map(\.kind) == [.grew, .added, .shrank, .gone])
    #expect(rows.compactMap(\.delta) == [80, 10, -4, -3])
    #expect(now.changes(since: old, files: true).count == 3)
    #expect(old.changes(since: now, files: false).isEmpty)
    #expect(now.changes(since: snapshot([:], root: "/elsewhere"), files: false).isEmpty)
}

@Test func missingDataAndTopFileDisplacementAreNeverReportedAsDeletion() throws {
    let old = snapshot(["project.folder": 100, "x": 1])
    let partial = snapshot(["project.folder": 20], days: 1, skipped: 2)
    #expect(partial.changes(since: old, files: false).allSatisfy { $0.kind == .uncertain && $0.delta == nil })
    let many = snapshot(Dictionary(uniqueKeysWithValues: (1...2050).map { ("file\($0)", Int64($0)) }), days: 1)
    #expect(many.truncated && many.children.count == 2048)
    for files in [true, false] {
        let row = try #require(many.changes(since: old, files: files).first { $0.id == "/test/x" })
        #expect(row.kind == .uncertain && row.after == nil && row.delta == nil)
    }
}

@Test func snapshotRetentionAndManualRemovalSurviveRestart() async throws {
    let box = try Sandbox()
    let archive = StorageArchive(directory: box.home)
    let first = snapshot(["old": 100], days: -12)
    let latest = snapshot(["latest": 20])
    _ = try await archive.update(.add(first), days: 30, now: day)
    _ = try await archive.update(.add(latest), days: 30, now: day)
    let loaded = try await StorageArchive(directory: box.home).update(.load, days: 30, now: day)
    #expect(loaded.snapshots.map(\.id) == [latest.id, first.id])
    let trimmed = try await archive.update(.load, days: 7, now: day)
    #expect(trimmed.snapshots.map(\.id) == [latest.id])
    let removed = try await archive.update(.remove(latest.id), days: 7, now: day)
    #expect(removed.snapshots.isEmpty)
    #expect(FileManager.default.fileExists(atPath: box.apps.path))
}

@Test func corruptArchiveIsNotOverwrittenByRoutineSamples() async throws {
    let box = try Sandbox()
    let file = try box.file("storage-v1.json", size: 23)
    let before = try Data(contentsOf: file)
    let archive = StorageArchive(directory: box.home)
    do {
        _ = try await archive.update(.add(snapshot([:])), days: 30)
        Issue.record("Damaged archive was overwritten")
    } catch { #expect(try Data(contentsOf: file) == before) }
    let empty = try await archive.update(.clear, days: 30)
    #expect(empty.snapshots.isEmpty && empty.samples.isEmpty)
}

@Test func snapshotHistoryCapsGlobalStorageAndHourlySamples() {
    var history = StorageHistory()
    history.snapshots = (0..<80).map { _ in snapshot([:]) }
    let volume = Volume(name: "Disk", capacity: 100, used: 60, free: 40, important: nil)
    history.samples = (0..<2210).map { SpaceSample(volume, date: day.addingTimeInterval(-Double($0))) }
    history.trim(days: 30, now: day)
    #expect(history.snapshots.count == 60)
    #expect(history.samples.count == 2200 && history.samples.last?.date == day)
}
