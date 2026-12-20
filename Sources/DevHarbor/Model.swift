import AppKit
import HarborCore
import SwiftUI

enum Page: String, CaseIterable, Identifiable {
    case overview = "Обзор"
    case junk = "Найти мусор"
    case disk = "Анализ диска"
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
        case .junk: "Временные файлы, старые журналы, кэши и следы сборок"
        case .disk: "Изучите содержимое диска или отдельной папки"
        case .caches: "Перед очисткой завершите сборки и закройте инструменты"
        case .simulators: "Выключенные устройства Xcode и Android Studio"
        case .docker: "Локальные образы Docker • слои могут использоваться совместно"
        case .applications: "Сторонние приложения и связанные файлы текущего пользователя"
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
    var projectFolder: URL?
    var volume = Volume.startup()
    var findings = Findings()
    var cacheSummary: [Candidate]?
    var apps: [Application] = []
    var current: Application?
    var query = "" {
        didSet {
            if page == .simulators || page == .docker {
                selected.formIntersection(visibleResources.map(\.id))
            }
        }
    }
    var visibleResources: [Candidate] {
        guard !query.isEmpty else { return findings.items }
        return findings.items.filter {
            [$0.title, $0.subtitle, $0.id].contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }
    var actionTitle: String {
        switch page {
        case .applications where current.map({ selected.contains($0.id) }) == true: "Удалить приложение…"
        case .simulators, .docker: "Удалить…"
        default: "В Корзину…"
        }
    }
    var selected = Set<String>()
    var history: [Receipt] = []
    let disk = DiskSession()
    private var loading = false
    var busy: Bool { page == .disk ? disk.busy : loading }
    var problem: String? { page == .disk ? disk.problem : loadingError }
    var changing = false
    var confirmation = false
    var clearHistory = false
    var message: String?
    var status: String?
    private var loadingError: String?
    private var work: Task<Void, Never>?
    private let inventory = Inventory()
    private let resources = Resources()
    private let journal = Journal()

    var chosen: [Candidate] { findings.items.filter { selected.contains($0.id) } }
    var filteredApps: [Application] {
        apps.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) ||
            $0.bundleID.localizedCaseInsensitiveContains(query) }
    }

    init() {
        do { history = try journal.load() }
        catch { message = error.localizedDescription }
    }

    private func start<T: Sendable>(_ operation: @Sendable @escaping () throws -> T,
                                    finish: @escaping (T) -> Void) {
        work?.cancel()
        loading = true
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
        else { stopLoading() }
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
        page = destination
        current = nil
        query = ""
        status = nil
        selected = []
        findings = Findings()
        if page != .disk { reload() }
    }

    func reload() {
        guard !changing else { return }
        volume = Volume.startup()
        selected = []
        findings = Findings()
        switch page {
        case .overview, .caches:
            start({ [inventory] in try inventory.caches() }) { result in
                self.cacheSummary = result.items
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
                if let previous, list.contains(previous) { self.inspect(previous) }
            }
        case .docker:
            start({ [resources] in try resources.docker() }) { self.findings = $0 }
        case .simulators:
            start({ [resources] in try resources.simulators() }) { self.findings = $0 }
        case .history:
            do { history = try journal.load() }
            catch { message = error.localizedDescription }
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
            self.selected = Set(result.items.filter { $0.risk != .possible }.map(\.id))
        }
    }

    func dropped(_ url: URL) -> Bool {
        guard !changing else { return false }
        if url.pathExtension.lowercased() == "app" {
            do {
                let app = try inventory.application(at: url)
                page = .applications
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
        if !selected.insert(id).inserted { selected.remove(id) }
    }

    func perform() {
        guard !changing, !chosen.isEmpty else { return }
        let items = chosen
        let app = current
        changing = true
        start({ [inventory] in
            Cleanup(inventory: inventory).perform(items, app: app) {
                !NSRunningApplication.runningApplications(withBundleIdentifier: $0.bundleID).isEmpty
            }
        }) { outcome in
            self.changing = false
            self.history.insert(contentsOf: outcome.receipts, at: 0)
            self.saveHistory()
            if !outcome.failures.isEmpty { self.message = outcome.failures.joined(separator: "\n") }
            self.status = outcome.receipts.isEmpty ? nil : "Выполнено операций: \(outcome.receipts.count) из \(items.count)"
            self.reload()
        }
    }

    func restore(_ receipt: Receipt) {
        changing = true
        start({
            do { try Trash().restore(receipt); return "" }
            catch { return error.localizedDescription }
        }) { error in
            self.changing = false
            guard error.isEmpty else { self.message = error; return }
            if let index = self.history.firstIndex(where: { $0.id == receipt.id }) {
                self.history[index].restored = true
                self.saveHistory()
            }
            self.status = "Восстановлено • " + receipt.title
        }
    }

    func saveHistory() {
        do { try journal.save(history) }
        catch { message = "Ошибка записи истории. \(error.localizedDescription)" }
    }
}
