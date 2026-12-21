import Foundation

/// A snapshot is an observation, never authority to remove a file.
package struct StorageSnapshot: Codable, Identifiable, Sendable {
    package struct Item: Codable, Sendable {
        package let path: String
        package let bytes: Int64
        package let folder: Bool
        init(_ entry: Entry) {
            path = entry.id
            bytes = entry.bytes
            folder = entry.folder
        }
    }

    package let id: UUID
    package let date: Date
    package let root: String
    package let bytes: Int64
    package let skipped: Int
    package let truncated: Bool
    package let children: [Item]
    package let largest: [Item]

    package init(root: URL, scan: Scan, date: Date = Date()) {
        id = UUID()
        self.date = date
        self.root = root.standardizedFileURL.path
        bytes = scan.bytes
        skipped = scan.skipped
        truncated = scan.children.count > 2048
        children = scan.children.prefix(2048).map(Item.init)
        largest = scan.largest.prefix(50).map(Item.init)
    }

    package struct Change: Identifiable, Sendable {
        package enum Kind: String, CaseIterable, Sendable {
            case added = "Новые", grew = "Выросли", shrank = "Уменьшились", gone = "Исчезли", uncertain = "Нет данных"
        }
        package let id: String
        package let before: Int64?
        package let after: Int64?
        package let folder: Bool
        package let kind: Kind
        package var delta: Int64? {
            kind == .uncertain ? nil : (after ?? 0) - (before ?? 0)
        }
    }

    package func changes(since old: Self, files: Bool) -> [Change] {
        guard root == old.root, old.date < date else { return [] }
        let previous = files ? old.largest : old.children
        let current = files ? largest : children
        var index = Dictionary(previous.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        var rows: [Change] = []
        let partial = skipped > 0 || old.skipped > 0
        for item in current {
            let prior = index.removeValue(forKey: item.path)
            if let prior, prior.bytes == item.bytes && prior.folder == item.folder { continue }
            let kind: Change.Kind
            if let prior {
                kind = prior.folder != item.folder || (item.folder && partial) ? .uncertain :
                    item.bytes > prior.bytes ? .grew : .shrank
            } else {
                kind = partial || (files ? previous.count >= 50 : old.truncated) ? .uncertain : .added
            }
            rows.append(Change(id: item.path, before: prior?.bytes, after: item.bytes, folder: item.folder, kind: kind))
        }
        for item in index.values {
            let unknown = partial || (files ? current.count >= 50 : truncated)
            rows.append(Change(id: item.path, before: item.bytes, after: nil, folder: item.folder,
                               kind: unknown ? .uncertain : .gone))
        }
        return rows.sorted {
            let left = $0.delta?.magnitude ?? 0, right = $1.delta?.magnitude ?? 0
            return left == right ? $0.id < $1.id : left > right
        }
    }
}

package struct SpaceSample: Codable, Identifiable, Sendable {
    package var id: Date { date }
    package let date: Date
    package let free: Int64
    package let used: Int64
    package let caches: Int64?
    package let builds: Int64?
    package init(_ volume: Volume, date: Date = Date(), caches: Int64? = nil, builds: Int64? = nil) {
        self.date = date
        free = volume.free
        used = volume.used
        self.caches = caches
        self.builds = builds
    }
}

package struct StorageHistory: Codable, Sendable {
    package var snapshots: [StorageSnapshot] = []
    package var samples: [SpaceSample] = []
    package init() {}

    mutating func trim(days: Int, now: Date) {
        let since = now.addingTimeInterval(-86_400 * Double(max(1, days)))
        snapshots = Array(snapshots.filter { $0.date >= since }.sorted { $0.date > $1.date }.prefix(60))
        samples = Array(samples.filter { $0.date >= since }.sorted { $0.date < $1.date }.suffix(2200))
    }
}

/// Serialize reads and writes across manual and scheduled scans, outside the UI actor.
package actor StorageArchive {
    private let file: URL
    private var cache: StorageHistory?
    package init(directory: URL) {
        file = directory.appending(component: "storage-v1.json")
    }

    package enum Action: Sendable {
        case load, add(StorageSnapshot), remove(UUID), sample(SpaceSample), clear
    }

    package func update(_ action: Action, days: Int, now: Date = Date()) throws -> StorageHistory {
        var history: StorageHistory
        if case .clear = action { history = StorageHistory() }
        else if let cache { history = cache }
        else {
            do { history = try JSONDecoder().decode(StorageHistory.self, from: Data(contentsOf: file)) }
            catch CocoaError.fileReadNoSuchFile { history = StorageHistory() }
        }
        let counts = (history.snapshots.count, history.samples.count)
        switch action {
        case .load, .clear: break
        case .add(let snapshot):
            history.snapshots.removeAll { $0.id == snapshot.id }
            history.snapshots.insert(snapshot, at: 0)
        case .remove(let id): history.snapshots.removeAll { $0.id == id }
        case .sample(let sample):
            history.samples.removeAll { $0.date == sample.date }
            history.samples.append(sample)
        }
        history.trim(days: days, now: now)
        if case .load = action, counts == (history.snapshots.count, history.samples.count) {
            cache = history
            return history
        }
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(history).write(to: file, options: .atomic)
        cache = history
        return history
    }
}
