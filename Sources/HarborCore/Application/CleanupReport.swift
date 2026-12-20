import Foundation

package struct CleanupReport: Codable, Identifiable, Sendable {
    package enum State: String, Codable, Sendable {
        case trash, removed, failed, skipped, unknown
    }
    package struct Row: Codable, Identifiable, Sendable {
        package let id: String
        package let title: String
        package let bytes: Int64?
        package let permanent: Bool
        package var category: String?
        package var state: State = .unknown
        package var reason: String?
    }
    package let id: UUID
    package let date: Date
    package let title: String
    package var rows: [Row]
    package var issues: [String] = []
    package var freeDelta: Int64?
    package var finished = false
    package var stopped = false
    package var completed: Int { rows.filter { $0.state == .trash || $0.state == .removed }.count }
    package var success: Bool { finished && issues.isEmpty && completed == rows.count && !stopped }
    package var trashedBytes: Int64 {
        rows.reduce(0) { $0 + ($1.state == .trash ? ($1.bytes ?? 0) : 0) }
    }

    package init(_ items: [Candidate], title: String) {
        id = UUID()
        date = Date()
        self.title = title
        rows = items.map {
            Row(id: $0.id, title: $0.title, bytes: $0.bytes, permanent: $0.url == nil,
                category: $0.leftoverID ?? $0.junk?.rawValue ?? $0.smartSource?.rawValue)
        }
    }

    package mutating func finish(_ outcome: Outcome) {
        finished = true
        stopped = outcome.stopped
        issues = outcome.failures
        for i in rows.indices {
            let item = rows[i]
            if outcome.completedIDs.contains(item.id) {
                rows[i].state = item.permanent ? .removed : .trash
            } else if let reason = outcome.errors[item.id] {
                rows[i].state = outcome.uncertain.contains(item.id) ? .unknown : .failed
                rows[i].reason = reason
            } else {
                rows[i].state = .skipped
                rows[i].reason = stopped ? "Остановлено пользователем" : issues.first
            }
        }
    }
}

package extension Journal {
    private var reportsURL: URL { directory.appending(path: "reports", directoryHint: .isDirectory) }

    func saveReport(_ report: CleanupReport) throws {
        try FileManager.default.createDirectory(at: reportsURL, withIntermediateDirectories: true)
        let file = reportsURL.appending(component: report.id.uuidString + ".json")
        try JSONEncoder().encode(report).write(to: file, options: .atomic)
    }

    private func reportFiles() throws -> [URL] {
        do {
            return try FileManager.default.contentsOfDirectory(at: reportsURL, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "json" && UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil }
        } catch CocoaError.fileReadNoSuchFile { return [] }
    }

    func reports(history: [Receipt]) throws -> [CleanupReport] {
        try reportFiles().map { file in
            try Task.checkCancellation()
            var report = try JSONDecoder().decode(CleanupReport.self, from: Data(contentsOf: file))
            if !report.finished {
                let paths = Set(history.filter { $0.batchID == report.id && $0.trashed != nil }.compactMap { $0.original?.path })
                for i in report.rows.indices where paths.contains(report.rows[i].id) {
                    report.rows[i].state = .trash
                }
            }
            return report
        }.sorted { $0.date > $1.date }
    }

    func clear() throws {
        try save([])
        for file in try reportFiles() { try FileManager.default.removeItem(at: file) }
    }
}
