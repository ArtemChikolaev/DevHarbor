import Foundation
import HarborCore
import Observation

@MainActor @Observable
final class DiskSession {
    private let scanner: any Measuring
    private var parents: [URL] = []
    private var snapshots: [URL: Scan] = [:]
    private var dates: [URL: Date] = [:]
    private(set) var measuredAt: Date?
    private var recency: [URL] = []
    var cachedCount: Int { snapshots.count }

    private func cache(_ scan: Scan, at url: URL) {
        guard scan.children.count <= 4096 else { return }
        snapshots[url] = scan
        dates[url] = measuredAt
        recency.append(url)
        while recency.count > 12 || snapshots.values.reduce(0, { $0 + $1.children.count + $1.largest.count }) > 8192 {
            let victim = recency.removeFirst()
            snapshots[victim] = nil
            dates[victim] = nil
            staleFolders.remove(victim)
        }
    }

    private var staleFolders = Set<URL>()
    private var job: Task<Void, Never>?
    private var generation = 0

    private(set) var root: URL?
    private(set) var scan: Scan?
    private(set) var progress = 0
    private(set) var problem: String?
    private(set) var cancelled = false
    private(set) var stale = false

    func markStale() {
        if scan != nil || busy { stale = true }
        staleFolders.formUnion(snapshots.keys)
    }
    var layout: DiskLayout = .chart
    var filter = DiskFilter()
    var largest = false
    var busy: Bool { job != nil }
    var canGoBack: Bool { !parents.isEmpty }

    init(scanner: any Measuring = DiskScanner()) { self.scanner = scanner }

    func analyze(_ url: URL, newRoot: Bool = false) {
        if newRoot {
            parents = []
            if root == url && busy { return }
            clearCache()
        } else if let root, root != url {
            parents.append(root)
        } else if root == url && (busy || scan != nil) {
            return
        }
        begin(url)
    }

    func back() {
        guard let parent = parents.popLast() else { return }
        begin(parent)
    }

    func refresh() {
        guard let root else { return }
        clearCache()
        begin(root)
    }

    private func clearCache() {
        snapshots.removeAll()
        dates.removeAll()
        recency.removeAll()
        staleFolders.removeAll()
    }

    func stop() {
        generation &+= 1
        job?.cancel()
        job = nil
        cancelled = true
    }

    private func begin(_ url: URL) {
        stop()
        root = url
        progress = 0
        largest = false
        filter = DiskFilter()
        cancelled = false
        stale = staleFolders.contains(url)
        problem = nil
        measuredAt = dates[url]
        scan = snapshots[url]
        guard scan == nil else {
            recency.removeAll { $0 == url }
            recency.append(url)
            return
        }
        let token = generation
        let update: ProgressSink = { [weak self] value in
            Task { @MainActor in
                guard let self, self.generation == token, self.busy else { return }
                self.progress = max(self.progress, value)
            }
        }
        job = Task { [weak self, scanner] in
            guard !Task.isCancelled else { return }
            let worker = Task.detached(priority: .utility) {
                try await ScanQueue.shared.run { try scanner.measure(url, details: true, progress: update) }
            }
            let result = await withTaskCancellationHandler {
                await worker.result
            } onCancel: { worker.cancel() }
            guard let self, self.generation == token, !Task.isCancelled else { return }
            self.job = nil
            switch result {
            case .success(let scan):
                self.measuredAt = Date()
                self.scan = scan
                if !self.stale { self.cache(scan, at: url) }
            case .failure(let error): self.problem = error.localizedDescription
            }
        }
    }
}
