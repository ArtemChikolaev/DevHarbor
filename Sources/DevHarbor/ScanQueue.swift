import Foundation

/// Bound background disk work without blocking a cooperative executor thread.
actor ScanQueue {
    static let shared = ScanQueue()
    private var slots = 2
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func run<T: Sendable>(_ operation: @Sendable () async throws -> T) async throws -> T {
        if slots > 0 { slots -= 1 }
        else { await withCheckedContinuation { waiting.append($0) } }
        defer {
            if waiting.isEmpty { slots += 1 }
            else { waiting.removeFirst().resume() }
        }
        try Task.checkCancellation()
        return try await operation()
    }
}
