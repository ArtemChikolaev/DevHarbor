import Foundation
import HarborCore
import Observation
import UserNotifications

struct Options: Codable, Equatable, Sendable {
    var profiles = CleanupProfile.presets
    var retention = 30
    var menuBar = false
    var monitoring = false
    var hours = 24
    var notifications = false
    var quietHours = 24
    var freeGB = 20
    var growthGB = 5
    var buildGB = 5
    var reminderDays = 30
    var firstRun = Date()
    var lastCleanup: Date?
    var lastNotice: Date?
    var lastCheck: Date?
    var watchedPath: String?

    func due(at now: Date) -> Bool {
        monitoring && now.timeIntervalSince(lastCheck ?? .distantPast) >= Double(hours) * 3600
    }

    func warnings(_ sample: SpaceSample, previous: SpaceSample?, largestBuild: Int64?) -> [String] {
        var warnings: [String] = []
        if freeGB > 0 && sample.free / 1_000_000_000 < freeGB {
            warnings.append("На Mac свободно \(sample.free.size)")
        }
        if growthGB > 0, let current = sample.caches, let prior = previous?.caches,
           (current - prior) / 1_000_000_000 >= growthGB {
            warnings.append("Кэши выросли на \((current - prior).size)")
        }
        if buildGB > 0, let largestBuild, largestBuild / 1_000_000_000 >= buildGB {
            warnings.append("Крупная сборка в DerivedData • \(largestBuild.size)")
        }
        if reminderDays > 0, sample.date.timeIntervalSince(lastCleanup ?? firstRun) >= Double(reminderDays) * 86400 {
            warnings.append("С последней очистки или начала наблюдений прошло \(reminderDays) дн. или больше")
        }
        return warnings
    }

    func canNotify(at now: Date) -> Bool {
        monitoring && notifications && now.timeIntervalSince(lastNotice ?? .distantPast) >= Double(quietHours) * 3600
    }
}

struct MonitorReading: Sendable {
    let volume: Volume
    let sample: SpaceSample
    let largestBuild: Int64?
    let snapshot: StorageSnapshot?
    let notes: [String]

    static func read(home: URL, watchedPath: String?) throws -> Self {
        var notes: [String] = []
        func scan(_ url: URL, optional: Bool = false) throws -> Scan? {
            try Task.checkCancellation()
            do {
                if optional && !FileManager.default.fileExists(atPath: url.path) { return nil }
                guard (try? Trash().identity(url)) != nil else { throw HarborError("Недоступный путь или ссылка") }
                let scan = try DiskScanner().measure(url)
                guard scan.isDirectory else { throw HarborError("Ожидалась папка") }
                if scan.skipped > 0 { notes.append("\(url.lastPathComponent) • пропущено \(scan.skipped)") }
                return scan
            } catch {
                try Task.checkCancellation()
                notes.append(url.lastPathComponent + " • " + error.localizedDescription)
                return nil
            }
        }
        let caches = try scan(home.appending(path: "Library/Caches"), optional: true)
        let builds = try scan(home.appending(path: "Library/Developer/Xcode/DerivedData"), optional: true)
        var snapshot: StorageSnapshot?
        if let watchedPath {
            let url = URL(filePath: watchedPath)
            if let result = try scan(url) { snapshot = StorageSnapshot(root: url, scan: result) }
        }
        let volume = Volume.startup()
        return Self(volume: volume, sample: SpaceSample(volume, caches: caches?.skipped == 0 ? caches?.bytes : nil,
                                                        builds: builds?.skipped == 0 ? builds?.bytes : nil),
                    largestBuild: builds?.children.first?.bytes, snapshot: snapshot, notes: notes)
    }
}

private final class NoticePresenter: NSObject, UNUserNotificationCenterDelegate, Sendable {
    static let shared = NoticePresenter()
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}

@MainActor
protocol StorageNotifier {
    func request() async throws -> Bool
    func deliver(_ messages: [String]) async throws
}

struct SystemNotifier: StorageNotifier {
    func request() async throws -> Bool {
        try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    func deliver(_ messages: [String]) async throws {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
            throw HarborError("Разрешите уведомления в настройках macOS.")
        }
        try Task.checkCancellation()
        center.delegate = NoticePresenter.shared
        let content = UNMutableNotificationContent()
        content.title = "DevHarbor • Проверка диска"
        content.body = messages.joined(separator: "\n")
        content.sound = .default
        let request = UNNotificationRequest(identifier: "storage-check", content: content, trigger: nil)
        try await center.add(request)
    }
}

@MainActor @Observable
final class Analytics {
    private let notifier: any StorageNotifier
    private let config: URL
    private let archive: StorageArchive
    private let home: URL
    private var invalidOptions = false
    private var lastAttempt: Date?
    var rescanTask: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var check: Task<Void, Never>?
    var running: Bool { check != nil }
    var history = StorageHistory()
    var saving = false
    var issue: String?
    var alerts: [String] = []
    var notificationStatus: String?
    var measuredVolume: Volume?
    var options: Options {
        didSet {
            guard oldValue != options else { return }
            if oldValue.monitoring && !options.monitoring { stopCheck() }
            if oldValue.watchedPath != options.watchedPath { stopCheck() }
            if oldValue.retention != options.retention { Task { await update(.load) } }
            persist()
        }
    }

    init(directory: URL, home: URL, notifier: any StorageNotifier = SystemNotifier()) {
        self.notifier = notifier
        config = directory.appending(component: "preferences-v1.json")
        archive = StorageArchive(directory: directory)
        self.home = home
        do {
            options = try JSONDecoder().decode(Options.self, from: Data(contentsOf: config))
        } catch {
            options = Options()
            if !((error as? CocoaError)?.code == .fileReadNoSuchFile) {
                invalidOptions = true
                issue = "Не удалось прочитать настройки. Изменения не будут сохранены."
            }
        }
    }

    // MenuBarExtra reports its current insertion on every scene update.
    // Avoid publishing an identical value and scheduling another update.
    func setMenuBar(_ enabled: Bool) {
        guard enabled != options.menuBar else { return }
        options.menuBar = enabled
    }

    private func persist() {
        guard !invalidOptions else { return }
        do {
            try FileManager.default.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(options).write(to: config, options: .atomic)
        } catch { issue = "Не удалось сохранить настройки. " + error.localizedDescription }
    }

    @discardableResult
    func update(_ action: StorageArchive.Action) async -> Bool {
        do {
            history = try await archive.update(action, days: options.retention)
            if !invalidOptions { issue = nil }
            return true
        } catch {
            if !Task.isCancelled { issue = "Ошибка истории замеров. " + error.localizedDescription }
            return false
        }
    }

    func start() {
        guard timer == nil else { return }
        timer = Task { [weak self] in
            await self?.update(.load)
            while !Task.isCancelled {
                guard self != nil else { return }
                await self?.tick()
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            }
        }
    }

    func tick(now: Date = Date()) async {
        if options.due(at: now), now.timeIntervalSince(lastAttempt ?? .distantPast) >= 900 {
            checkNow()
            return
        }
        if !running, now.timeIntervalSince(history.samples.last?.date ?? .distantPast) >= 3600 {
            let volume = Volume.startup()
            if volume.capacity > 0 { await update(.sample(SpaceSample(volume, date: now))) }
        }
    }

    func stopCheck() {
        check?.cancel()
        check = nil
    }

    func checkNow() {
        guard !running else { return }
        lastAttempt = Date()
        let path = options.watchedPath
        check = Task { [home] in
            defer { if !Task.isCancelled { check = nil } }
            let job = Task.detached(priority: .utility) {
                try await ScanQueue.shared.run { try MonitorReading.read(home: home, watchedPath: path) }
            }
            do {
                let reading = try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
                try Task.checkCancellation()
                guard reading.volume.capacity > 0 else { throw HarborError("Данные тома недоступны") }
                let previous = history.samples.last { $0.caches != nil }
                guard await update(.sample(reading.sample)) else { return }
                if let snapshot = reading.snapshot { await update(.add(snapshot)) }
                try Task.checkCancellation()
                measuredVolume = reading.volume
                options.lastCheck = reading.sample.date
                let warnings = options.warnings(reading.sample, previous: previous, largestBuild: reading.largestBuild)
                alerts = warnings + reading.notes
                try await sendIfNeeded(warnings, at: reading.sample.date)
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
        }
    }

    func sendIfNeeded(_ messages: [String], at date: Date) async throws {
        guard !messages.isEmpty && options.canNotify(at: date) else { return }
        try await notifier.deliver(messages)
        options.lastNotice = date
    }

    func enableNotifications() {
        Task {
            do {
                let granted = try await notifier.request()
                options.notifications = granted && options.monitoring
                notificationStatus = granted ? nil : "Разрешите уведомления DevHarbor в настройках macOS."
            } catch { notificationStatus = error.localizedDescription }
        }
    }
}

extension Model {
    func saveSnapshot(root: URL, scan: Scan) {
        guard !analytics.saving, !disk.stale, let date = disk.measuredAt else { return }
        analytics.saving = true
        Task {
            defer { analytics.saving = false }
            let snapshot = StorageSnapshot(root: root, scan: scan, date: date)
            if !analytics.history.snapshots.contains(where: { $0.root == snapshot.root && $0.date == date }) {
                guard await analytics.update(.add(snapshot)) else { message = analytics.issue; return }
            }
            comparisonRoot = snapshot.root
            navigate(.changes)
        }
    }
}
