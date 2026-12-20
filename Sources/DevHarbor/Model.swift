import AppKit
import HarborCore
import SwiftUI

enum Page: String, CaseIterable, Identifiable {
    case overview = "Обзор"
    case junk = "Найти мусор"
    case disk = "Анализ диска"
    case tools = "Инструменты"
    case caches = "Кэши и сборки"
    case simulators = "Эмуляторы"
    case docker = "Docker"
    case applications = "Приложения"
    case history = "История"

    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .overview: "square.grid.2x2.fill"
        case .junk: "sparkles"
        case .disk: "chart.pie.fill"
        case .tools: "wrench.and.screwdriver.fill"
        case .caches: "hammer.fill"
        case .simulators: "iphone.gen3"
        case .docker: "shippingbox.fill"
        case .applications: "square.stack.3d.up.fill"
        case .history: "clock.arrow.circlepath"
        }
    }

    var caption: String {
        switch self {
        case .overview: "Хранилище Mac и инструменты очистки"
        case .junk: "Кэши, журналы, временные файлы и следы сборок"
        case .disk: "Изучите содержимое диска или отдельной папки"
        case .tools: "Индексы, пакеты и артефакты сборок • закройте IDE и остановите сборки"
        case .caches: "Перед очисткой завершите сборки и закройте инструменты"
        case .simulators: "Устаревшие • запуск более 90 дней назад или от 30 дней без рантайма"
        case .docker: "По дате создания образа • слои могут использоваться совместно"
        case .applications: "Сторонние приложения и связанные файлы"
        case .history: "Восстановление доступно до очистки Корзины"
        }
    }
}

extension Int64 {
    var size: String {
        formatted(.byteCount(style: .file, spellsOutZero: false).locale(Locale(identifier: "ru_RU")))
    }
}

extension URL {
    var shortPath: String { (path as NSString).abbreviatingWithTildeInPath }
}

extension Collection where Element == Candidate {
    var total: Int64 { reduce(0) { $0 + ($1.bytes ?? 0) } }
}

@MainActor @Observable
final class Model {
    var page: Page = .overview
    var includeDownloads = false
    var hideRecent = false { didSet { filtersChanged() } }
    var projectFolder: URL?
    var volume = Volume.startup()
    var findings = Findings()
    var cacheSummary: [CacheSection]?
    var apps: [Application] = []
    var current: Application?
    var age = AgeFilter.all { didSet { filtersChanged() } }
    var missingOnly = false { didSet { filtersChanged() } }
    var query = "" { didSet { filtersChanged() } }

    private func filtersChanged() {
        if page == .applications {
            if let current, !filteredApps.contains(current) {
                stopLoading()
                self.current = nil
                findings = Findings()
                selected = []
            }
        } else if !selected.isEmpty {
            selected.formIntersection(visibleResources.filter { $0.blockedReason == nil }.map(\.id))
        }
    }

    var visibleResources: [Candidate] {
        guard page != .applications else { return findings.items }
        if query.isEmpty && !missingOnly && !hideRecent && age == .all { return findings.items }
        let now = Date()
        return findings.items.filter { item in
            (!hideRecent || (item.activity?.days(at: now) ?? 0) >= 7) &&
            age.matches(item.activity, now: now) && (!missingOnly || item.missingRuntime) &&
            (query.isEmpty || [item.title, item.subtitle, item.id, item.cacheGroup ?? ""].contains { $0.localizedCaseInsensitiveContains(query) })
        }
    }

    func selectVisible(where include: (Candidate) -> Bool) {
        selected = Set(visibleResources.filter { $0.blockedReason == nil && include($0) }.map(\.id))
    }

    func setSafeJunk(_ enabled: Bool, group: JunkKind? = nil) {
        guard page == .junk, !changing else { return }
        let ids = visibleResources.filter {
            $0.safeForJunkSelection && (group == nil || $0.junk == group)
        }.map(\.id)
        if enabled { selected.formUnion(ids) }
        else { selected.subtract(ids) }
    }

    func setSafeTools(_ enabled: Bool, group: String? = nil) {
        guard page == .tools, !changing else { return }
        let ids = visibleResources.filter {
            $0.blockedReason == nil && $0.risk == .cache && (group == nil || $0.cacheGroup == group)
        }.map(\.id)
        if enabled { selected.formUnion(ids) }
        else { selected.subtract(ids) }
    }

    func selectAvailableCaches() {
        guard page == .junk, !changing else { return }
        selected.formUnion(visibleResources.filter {
            $0.junk == .caches && $0.blockedReason == nil
        }.map(\.id))
    }

    var actionTitle: String {
        switch page {
        case .applications where current.map({ selected.contains($0.id) }) == true: "Удалить приложение…"
        case .simulators, .docker: "Удалить…"
        default: "В Корзину…"
        }
    }
    private var batchTitle: String {
        switch page {
        case .applications:
            guard let current else { return "Очистка данных приложений" }
            let action = selected.contains(current.id) ? "Удаление приложения" : "Очистка данных"
            return "\(action) «\(current.name)»"
        case .simulators: return "Удаление эмуляторов"
        case .docker: return "Удаление образов Docker"
        case .tools: return "Очистка инструментов разработки"
        case .caches: return "Очистка кэшей и сборок"
        case .junk:
            let groups = Set(chosen.compactMap(\.junk))
            if groups.count == 1, let group = groups.first { return "Очистка • " + group.rawValue }
            return "Очистка мусора"
        default: return "Перенос в Корзину"
        }
    }

    var selected = Set<String>()
    var history: [Receipt] = []
    var restoreStates: [UUID: Receipt.RestoreState] = [:]
    let disk = DiskSession()
    private var loading = false
    var busy: Bool { page == .disk ? disk.busy : loading }
    var problem: String? { page == .disk ? disk.problem : loadingError }
    var changing = false
    var completed = 0
    var batchCount = 0
    var stopRequested = false
    var cancelled = false
    var confirmation = false
    var clearHistory = false
    var message: String?
    var status: String?
    private var loadingError: String?
    private var work: Task<Void, Never>?
    private let inventory: Inventory
    private let resources = Resources()
    private let journal: Journal

    var chosen: [Candidate] { visibleResources.filter { $0.blockedReason == nil && selected.contains($0.id) } }
    var filteredApps: [Application] {
        apps.filter { age.matches($0.activity) && (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) ||
            $0.bundleID.localizedCaseInsensitiveContains(query)) }
    }

    init(inventory: Inventory = Inventory(), journal: Journal = Journal()) {
        self.inventory = inventory
        self.journal = journal
    }

    private func start<T: Sendable>(_ operation: @Sendable @escaping () async throws -> T,
                                    finish: @escaping (T) -> Void) {
        work?.cancel()
        loading = true
        cancelled = false
        loadingError = nil
        work = Task {
            let job = Task.detached(priority: .userInitiated, operation: operation)
            do {
                let value = try await withTaskCancellationHandler {
                    try await job.value
                } onCancel: { job.cancel() }
                guard !Task.isCancelled else { return }
                loading = false
                finish(value)
            } catch {
                guard !Task.isCancelled else { return }
                loading = false
                loadingError = error.localizedDescription
            }
        }
    }

    func stop() {
        guard !changing else { return }
        if page == .disk { disk.stop() }
        else { stopLoading(); cancelled = true }
    }

    private func stopLoading() {
        work?.cancel()
        loading = false
        loadingError = nil
    }

    func navigate(_ destination: Page) {
        guard !changing else { return }
        guard page != destination else { return }
        stopLoading()
        cancelled = false
        page = destination
        current = nil
        query = ""
        age = .all
        missingOnly = false
        hideRecent = false
        status = nil
        selected = []
        findings = Findings()
        if page != .disk { reload() }
    }

    func reload() {
        guard !changing else { return }
        volume = Volume.startup()
        selected = []
        cancelled = false
        findings = Findings()
        switch page {
        case .tools:
            start({ [inventory] in try inventory.tools() }) { self.findings = $0 }
        case .overview, .caches:
            cacheSummary = nil
            start({ [inventory] in try inventory.caches() }) { result in
                self.cacheSummary = CacheSection.sections(result.items)
                self.findings = result
            }
        case .junk:
            start({ [includeDownloads, projectFolder] in
                try JunkFinder().find(downloads: includeDownloads, project: projectFolder)
            }) { self.findings = $0 }
        case .disk:
            disk.refresh()
        case .applications:
            let previous = current
            current = nil
            start({ [inventory] in try inventory.applications() }) { list in
                self.apps = list
                if let previous, let updated = self.filteredApps.first(where: { $0.id == previous.id }) { self.inspect(updated) }
            }
        case .docker:
            start({ [resources] in try resources.docker() }) { self.findings = $0 }
        case .simulators:
            start({ [resources] in try resources.simulators() }) { self.findings = $0 }
        case .history:
            start({ [journal] in
                let records = try journal.loadForRestore()
                var states: [UUID: Receipt.RestoreState] = [:]
                for record in records where !record.restored && record.trashed != nil {
                    try Task.checkCancellation()
                    states[record.id] = record.restoreState
                }
                return (records, states)
            }) { records, states in
                self.history = records
                self.restoreStates = states
            }
        }
    }

    func analyze(_ url: URL, newRoot: Bool = false) {
        guard !changing else { return }
        if page != .disk { navigate(.disk) }
        disk.analyze(url, newRoot: newRoot)
    }

    func chooseProjects() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Добавить папку проектов"
        if panel.runModal() == .OK, let url = panel.url {
            projectFolder = url
            reload()
        }
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Сканировать"
        if panel.runModal() == .OK, let url = panel.url { analyze(url, newRoot: true) }
    }

    func inspect(_ app: Application) {
        current = app
        findings = Findings()
        selected = []
        let shared = apps.contains { $0.id != app.id && $0.bundleID.lowercased() == app.bundleID.lowercased() }
        start({ [inventory] in try inventory.related(to: app, sharedID: shared) }) { result in
            self.findings = result
            self.selected = [app.id]
        }
    }

    func dropped(_ url: URL) -> Bool {
        guard !changing else { return false }
        if url.pathExtension.lowercased() == "app" {
            do {
                let app = try inventory.application(at: url)
                page = .applications
                age = .all
                missingOnly = false
                query = ""
                current = app
                reload()
            } catch { message = error.localizedDescription }
            return true
        }
        if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
            analyze(url, newRoot: true)
            return true
        }
        return false
    }

    func toggle(_ id: String) {
        guard visibleResources.contains(where: { $0.id == id && $0.blockedReason == nil }) else { return }
        if let app = current, findings.items.contains(where: { $0.id == id && $0.risk == .service }),
           !selected.contains(app.id) { return }
        if !selected.insert(id).inserted {
            selected.remove(id)
            if id == current?.id {
                selected.subtract(findings.items.filter { $0.risk == .service }.map(\.id))
            }
        }
    }

    func perform() {
        let items = chosen
        guard !changing, !items.isEmpty else { return }
        let app = current
        let title = batchTitle
        completed = 0
        batchCount = items.count
        stopRequested = false
        changing = true
        let proceed: @Sendable (Int) async -> Bool = { [weak self] index in
            guard let self else { return false }
            return await self.updateProgress(index)
        }
        start({ [inventory, journal] in
            do { try journal.prepare() }
            catch { return Outcome(failure: "История недоступна. Операция отменена. \(error.localizedDescription)") }
            var result = await Cleanup(inventory: inventory).perform(items, app: app, batchTitle: title, shouldProceed: proceed,
                                                                   record: journal.record, systemMove: WorkspaceTrash.move) {
                !NSRunningApplication.runningApplications(withBundleIdentifier: $0.bundleID).isEmpty
            }
            if !result.receipts.isEmpty {
                do { try journal.save(journal.load()) }
                catch { result.failures.append("Ошибка сохранения истории. \(error.localizedDescription)") }
            }
            return result
        }) { outcome in
            self.changing = false
            self.batchCount = 0
            if !outcome.receipts.isEmpty {
                self.history.insert(contentsOf: outcome.receipts, at: 0)
                self.disk.markStale()
            }
            let summary = "Обработано объектов: \(outcome.receipts.count) из \(items.count)"
            if !outcome.failures.isEmpty {
                self.message = ([summary] + outcome.failures + [self.message].compactMap { $0 }).joined(separator: "\n")
            }
            self.status = self.stopRequested ? "Остановлено • " + summary : (outcome.receipts.isEmpty ? nil : summary)
            self.reload()
        }
    }

    private func updateProgress(_ index: Int) -> Bool {
        completed = index
        return !stopRequested
    }

    func restoreApplication(_ plan: ApplicationRestore) {
        guard !changing, !plan.pending.isEmpty else { return }
        changing = true
        status = nil
        start({ [journal] in
            do { try plan.perform(journal: journal); return "" }
            catch { return error.localizedDescription }
        }) { problem in
            self.changing = false
            self.disk.markStale()
            if problem.isEmpty {
                self.status = "Восстановлено • " + plan.bundle.lastPathComponent
            } else {
                self.message = problem + "\nПроверьте состояние каждого объекта в истории."
            }
            self.reload()
        }
    }

    func restore(_ receipt: Receipt) {
        guard !changing else { return }
        changing = true
        start({ [journal] in
            var moved = false
            do {
                var history = try journal.load()
                guard let index = history.firstIndex(where: { $0.id == receipt.id }) else {
                    throw HarborError("Запись больше недоступна.")
                }
                try Trash().restore(history[index])
                moved = true
                history[index].restored = true
                try journal.save(history)
                return (true, "")
            } catch { return (moved, error.localizedDescription) }
        }) { moved, error in
            self.changing = false
            if !error.isEmpty { self.message = error }
            guard moved else { return }
            if let index = self.history.firstIndex(where: { $0.id == receipt.id }) {
                self.history[index].restored = true
            }
            self.disk.markStale()
            self.volume = Volume.startup()
            self.status = "Восстановлено • " + receipt.title
        }
    }

    func eraseHistory() {
        guard !changing else { return }
        changing = true
        start({ [journal] in
            do { try journal.save([]); return "" }
            catch { return error.localizedDescription }
        }) { error in
            self.changing = false
            if error.isEmpty { self.history = [] }
            else { self.message = error }
        }
    }
}
