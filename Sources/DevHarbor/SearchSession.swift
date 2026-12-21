import Foundation
import HarborCore
import Observation

/// Owns one search independently of the visible tab. An empty result, error or cancellation
/// is also a completed visit and must not trigger another search on navigation.
@MainActor @Observable
final class SearchSession {
    var findings = Findings() { didSet { filteredByRules = nil } }
    @ObservationIgnored var filteredByRules: [Candidate]?
    var query = ""
    var age = AgeFilter.all
    var stale = false
    var updated: Date?
    // A background search may have enumerated a file just before another tab removed it.
    private(set) var removedIDs = Set<String>()

    func remove(_ ids: Set<String>) {
        if busy { removedIDs.formUnion(ids) }
        findings.items.removeAll { ids.contains($0.id) }
    }

    func publish(_ result: Findings) {
        findings = result
        if !removedIDs.isEmpty { findings.items.removeAll { removedIDs.contains($0.id) } }
    }

    private(set) var started = false
    private(set) var cancelled = false
    private(set) var problem: String?
    private var work: Task<Void, Never>?
    var busy: Bool { work != nil }

    func stop(cancelled: Bool = true) {
        work?.cancel()
        work = nil
        problem = nil
        self.cancelled = cancelled
    }

    func start<T: Sendable>(scan: Bool = true, _ operation: @Sendable @escaping () async throws -> T,
                            finish: @escaping (T) -> Void) {
        stop(cancelled: false)
        removedIDs.removeAll()
        started = true
        if scan { updated = nil }
        work = Task {
            guard !Task.isCancelled else { return }
            let job = Task.detached(priority: .userInitiated) {
                if scan { return try await ScanQueue.shared.run(operation) }
                return try await operation()
            }
            let result = await withTaskCancellationHandler {
                await job.result
            } onCancel: { job.cancel() }
            guard !Task.isCancelled else { return }
            work = nil
            switch result {
            case .success(let value):
                if scan { updated = Date() }
                finish(value)
            case .failure(let error): problem = error.localizedDescription
            }
        }
    }
}
