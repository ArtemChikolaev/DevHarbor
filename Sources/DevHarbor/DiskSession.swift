import Foundation
import HarborCore
import Observation

@MainActor @Observable
final class DiskSession {
    private struct Parent {
        let url: URL
        let scan: Scan?
    }

    private let scanner: any Measuring
    private var parents: [Parent] = []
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
        parents = parents.map { Parent(url: $0.url, scan: nil) }
    }
    var largest = false
    var busy: Bool { job != nil }
    var canGoBack: Bool { !parents.isEmpty }

    init(scanner: any Measuring = DiskScanner()) { self.scanner = scanner }

    func analyze(_ url: URL, newRoot: Bool = false) {
        if newRoot {
            parents = []
        } else if let root, root != url {
            // Keep compact ancestor listings so Back doesn't rescan an entire volume.
            parents.append(Parent(url: root, scan: (scan?.children.count ?? 0) <= 4096 ? scan : nil))
        }
        begin(url)
    }

    func back() {
        guard let parent = parents.popLast() else { return }
        begin(parent.url, cached: parent.scan)
    }

    func refresh() {
        guard let root else { return }
        parents = parents.map { Parent(url: $0.url, scan: nil) }
        begin(root)
    }

    func stop() {
        generation &+= 1
        job?.cancel()
        job = nil
        cancelled = true
    }

    private func begin(_ url: URL, cached: Scan? = nil) {
        stop()
        root = url
        progress = 0
        largest = false
        cancelled = false
        stale = false
        problem = nil
        scan = cached
        guard cached == nil else { return }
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
                try scanner.measure(url, details: true, progress: update)
            }
            let result = await withTaskCancellationHandler {
                await worker.result
            } onCancel: { worker.cancel() }
            guard let self, self.generation == token, !Task.isCancelled else { return }
            self.job = nil
            switch result {
            case .success(let scan): self.scan = scan
            case .failure(let error): self.problem = error.localizedDescription
            }
        }
    }
}
