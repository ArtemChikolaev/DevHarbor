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
    package var runtimeBuild: String?
    package var runtimeProfile: String?
    package var runtimeCheckedAt: Date?
    package var retainedAssetBytes: Int64?
    package var remainingDevices: Int?
    package var remainingDeviceBytes: Int64?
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
        if items.count == 1, case .runtime(let target) = items[0].operation {
            runtimeBuild = target.build
            runtimeProfile = target.profile
        }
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

    func confirmRuntime(id: UUID, using snapshot: RuntimeReport) throws -> CleanupReport? {
        let file = reportsURL.appending(component: id.uuidString + ".json")
        let original = try Data(contentsOf: file)
        var report = try JSONDecoder().decode(CleanupReport.self, from: original)
        guard report.id == id, report.pendingRuntime, report.updateRuntime(snapshot) else { return nil }
        try Task.checkCancellation()
        guard try Data(contentsOf: file) == original else { return nil }
        try saveReport(report)
        return report
    }

    func reports(history: [Receipt], refreshingWith resources: Resources? = nil) throws -> [CleanupReport] {
        // An unavailable Xcode must not hide unrelated cleanup history.
        lazy var snapshot = try? resources?.runtimeReport()
        return try reportFiles().map { file in
            try Task.checkCancellation()
            var report = try JSONDecoder().decode(CleanupReport.self, from: Data(contentsOf: file))
            if report.pendingRuntime, report.id.uuidString == file.deletingPathExtension().lastPathComponent,
               let snapshot, let confirmed = try confirmRuntime(id: report.id, using: snapshot) {
                report = confirmed
            }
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

package extension CleanupReport {
    static let waitingForRuntime = "Команда принята. Подтверждение Xcode ещё не получено."
    private static let legacyWait = "Xcode пока не подтвердил удаление среды. Позже обновите список."

    var runtimeUUID: UUID? {
        guard rows.count == 1, rows[0].permanent, rows[0].id.hasPrefix("runtime:") else { return nil }
        return UUID(uuidString: String(rows[0].id.dropFirst("runtime:".count)))
    }

    var pendingRuntime: Bool {
        guard finished, !stopped, runtimeUUID != nil, rows[0].state == .unknown else { return false }
        return rows[0].reason == Self.waitingForRuntime || rows[0].reason == Self.legacyWait
    }

    /// The original free-space measurement is immutable. A later scan can only confirm registration.
    @discardableResult
    mutating func updateRuntime(_ snapshot: RuntimeReport) -> Bool {
        guard let uuid = runtimeUUID, let ids = snapshot.registeredIDs, !ids.contains(uuid),
              pendingRuntime || rows[0].state == .removed else { return false }
        let row = rows[0]
        if pendingRuntime {
            guard !snapshot.groups.contains(where: {
                $0.build != "—" && ($0.build == runtimeBuild || $0.name == row.title)
            }) else { return false }
            issues.removeAll { $0 == row.title + " • " + (row.reason ?? "") }
            rows[0].reason = nil
            rows[0].state = .removed
        }
        runtimeCheckedAt = Date()
        let assets = snapshot.assets.filter {
            if let runtimeBuild { return $0.build == runtimeBuild }
            return "iOS " + $0.version == row.title
        }
        if !assets.isEmpty {
            retainedAssetBytes = assets.reduce(0) { $0 + $1.bytes }
            if runtimeBuild == nil, assets.count == 1 { runtimeBuild = assets[0].build }
        }
        // Older reports have neither a profile ID nor the build. Only use an unambiguous
        // missing simulator family for display. Deletion always rechecks actual UDIDs.
        let family = row.title.split(separator: ".").prefix(2).joined(separator: ".")
        let matches = snapshot.groups.filter {
            $0.build == "—" && ($0.identifier == runtimeProfile || (runtimeProfile == nil && $0.name == family))
        }
        if matches.count == 1 || (matches.isEmpty && runtimeProfile != nil) {
            let devices = matches.first?.devices ?? []
            remainingDevices = devices.count
            if devices.allSatisfy({ $0.bytes != nil }) {
                remainingDeviceBytes = devices.reduce(0) { $0 + ($1.bytes ?? 0) }
            }
        }
        return true
    }

    // Present late confirmations in Operations without forging a second receipt on disk.
    var confirmedRuntimeRecord: Receipt? {
        guard runtimeUUID != nil, runtimeCheckedAt != nil, rows[0].state == .removed else { return nil }
        return Receipt(id: id, date: date, title: rows[0].title, bytes: rows[0].bytes,
                       original: nil, trashed: nil, identity: nil, batchID: id, batchTitle: title)
    }
}
