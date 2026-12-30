import AppKit
import HarborCore
import SwiftUI

enum Page: String, CaseIterable, Identifiable {
    case overview = "Обзор"
    case junk = "Умная очистка"
    case changes = "Что заняло место?"
    case profiles = "Профили очистки"
    case disk = "Анализ диска"
    case tools = "Кэши инструментов"
    case projects = "Проекты"
    case flutter = "Flutter и Dart"
    case xcode = "Xcode"
    case leftovers = "Остатки приложений"
    case startup = "Автозапуск"
    case exclusions = "Исключения"
    case settings = "Настройки"
    case caches = "Кэши и сборки"
    case simulators = "Симуляторы"
    case android = "Android"
    case docker = "Docker"
    case applications = "Установленные"
    case history = "История"

    var id: String { rawValue }
    var isTool: Bool { self == .tools || self == .flutter }
    var isCache: Bool { self == .caches || self == .xcode }
    var readOnly: Bool { self == .startup }
    var symbol: String {
        switch self {
        case .projects: "folder.fill"
        case .flutter: "chevron.left.forwardslash.chevron.right"
        case .xcode: "hammer"
        case .leftovers: "tray.full"
        case .startup: "power"
        case .exclusions: "shield.fill"
        case .settings: "gearshape.fill"
        case .overview: "square.grid.2x2.fill"
        case .junk: "sparkles"
        case .changes: "chart.line.uptrend.xyaxis"
        case .profiles: "slider.horizontal.3"
        case .disk: "chart.pie.fill"
        case .tools: "wrench.and.screwdriver.fill"
        case .caches: "hammer.fill"
        case .simulators: "iphone.gen3"
        case .android: "smartphone"
        case .docker: "shippingbox.fill"
        case .applications: "square.stack.3d.up.fill"
        case .history: "clock.arrow.circlepath"
        }
    }

    var caption: String {
        switch self {
        case .projects: "Сборки и зависимости старше 30 дней в выбранных папках"
        case .flutter: "Артефакты Flutter и FVM, индексы Dart, пакеты Pub"
        case .xcode: "Среды выполнения, архивы, символы устройств и кэши Xcode"
        case .leftovers: "Проверьте данные удалённых приложений перед переносом в Корзину"
        case .startup: "Разрешение запуска при входе • работающие процессы не останавливаются"
        case .exclusions: "Защищённые объекты видны в результатах, но недоступны для очистки"
        case .settings: "Параметры DevHarbor и сведения о приложении"
        case .overview: "Хранилище Mac и инструменты очистки"
        case .junk: "Файлы, проекты, остатки приложений и ресурсы разработки"
        case .changes: "Сравнение снимков одной папки • данные хранятся на Mac"
        case .profiles: "Сохранённые условия для умной очистки"
        case .disk: "Изучите содержимое диска или отдельной папки"
        case .tools: "Индексы, пакеты и артефакты сборок • закройте IDE и остановите сборки"
        case .caches: "Перед очисткой завершите сборки и закройте инструменты"
        case .android: "Виртуальные устройства и пакеты SDK • перед удалением завершите сборки"
        case .simulators: "Устройства Apple • более 90 дней без запуска или от 30 дней без рантайма"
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
    let analytics: Analytics
    var comparisonRoot: String?
    var activeProfile: CleanupProfile?
    var runtimeReport: RuntimeReport?
    var xcodePane: XcodePane = .runtimes {
        didSet {
            guard page == .xcode else { return }
            selected = []
            query = ""
            age = .all
            loadIfNeeded()
        }
    }
    var selectedRuntime: String? { didSet { filtersChanged() } }
    var androidPane: AndroidPane = .all { didSet { filtersChanged() } }

    func reviewRuntime(_ id: String) {
        guard page == .xcode, xcodePane == .runtimes, !busy, !changing, !confirmation,
              rulesError == nil, visibleResources.contains(where: { $0.id == id && $0.blockedReason == nil })
        else { return }
        selected = [id]
        confirmation = true
    }

    func showDevices(_ identifier: String? = nil, missing: Bool = false) {
        guard !changing, !confirmation else { return }
        navigate(.simulators)
        selected = []
        selectedRuntime = identifier
        query = ""
        age = .all
        missingOnly = missing
        if !busy && (missing || stale || cancelled) { reload() }
    }
    private let sessions = Dictionary(uniqueKeysWithValues: Page.allCases.map { ($0, SearchSession()) })
    private func session(for page: Page) -> SearchSession {
        sessions[page == .overview || (page == .xcode && xcodePane != .runtimes) ? .caches : (page == .flutter ? .tools : page)]!
    }
    private var session: SearchSession { session(for: page) }
    var findings: Findings {
        get { session.findings }
        set { session.findings = newValue }
    }
    var age: AgeFilter {
        get { sessions[page]!.age }
        set { sessions[page]!.age = newValue; filtersChanged() }
    }
    var query: String {
        get { sessions[page]!.query }
        set { sessions[page]!.query = newValue; filtersChanged() }
    }
    var includeDownloads = false
    var projectFolders = (UserDefaults.standard.stringArray(forKey: "projectFolders") ?? [])
        .filter { $0.hasPrefix("/") }.map { URL(filePath: $0, directoryHint: .isDirectory) }
    private var scannedDownloads = false
    private var projectsRoot: [URL] = []
    private var scannedProjects: [URL] = []
    var scanStep = 0
    var scanCount = 1
    var scanLabel = ""
    var smartFilter: SmartFilter = .all { didSet { filtersChanged() } }
    var scopeChanged: Bool {
        page == .projects && projectFolders != projectsRoot ||
        page == .junk && (includeDownloads != scannedDownloads || projectFolders != scannedProjects)
    }
    private var recentHidden = false
    var hideRecent: Bool {
        get { page == .junk && recentHidden }
        set { recentHidden = newValue; filtersChanged() }
    }
    private var runtimeMissing = false
    var missingOnly: Bool {
        get { page == .simulators && runtimeMissing }
        set { runtimeMissing = newValue; filtersChanged() }
    }

    var hasFilters: Bool {
        !query.isEmpty || age != .all ||
        (page == .simulators && (missingOnly || selectedRuntime != nil)) ||
        (page == .android && androidPane != .all) ||
        (page == .junk && (hideRecent || smartFilter != .all || activeProfile != nil))
    }

    func resetFilters() {
        selected = []
        query = ""
        age = .all
        switch page {
        case .simulators:
            selectedRuntime = nil
            missingOnly = false
        case .android: androidPane = .all
        case .junk:
            hideRecent = false
            smartFilter = .all
            activeProfile = nil
        default: break
        }
    }
    var volume = Volume.startup()
    var cacheSummary: [CacheSection]?
    var apps: [Application] = []
    private var runningIDs = Set<String>()
    var currentRunning: Bool {
        guard let current else { return false }
        return runningIDs.contains(current.bundleID.lowercased())
    }

    func refreshRunningApps(_ apps: [NSRunningApplication] = NSWorkspace.shared.runningApplications) {
        let ids = Set(apps.compactMap { $0.isTerminated ? nil : $0.bundleIdentifier?.lowercased() })
        guard ids != runningIDs else { return }
        let exited = runningIDs.subtracting(ids)
        let changed = runningIDs.symmetricDifference(ids)
        recentExits = recentExits.filter { !ids.contains($0.key) && $0.value.duration(to: .now) < .seconds(10) }
        for id in exited { recentExits[id] = .now }
        related = related.filter { !changed.contains($0.key.bundleID.lowercased()) }
        updateRunningApps(ids)
        if !changing, let inspected, exited.contains(inspected.bundleID.lowercased()) {
            if page == .applications { inspect(inspected) }
            else { session(for: .applications).stale = true }
        }
    }

    func updateRunningApps(_ ids: Set<String>) {
        guard ids != runningIDs else { return }
        runningIDs = ids
        if currentRunning && !changing {
            selected = []
            confirmation = false
        }
    }
    private var inspected: Application?
    private var recentExits: [String: ContinuousClock.Instant] = [:]
    var waitingForExit: Bool {
        guard let current, busy else { return false }
        return changing ? batchCount == 0 : recentExits[current.bundleID.lowercased()] != nil
    }
    private var related: [Application: Findings] = [:]
    var current: Application? {
        get { page == .applications ? inspected : nil }
        set { inspected = newValue }
    }

    private func filtersChanged() {
        if page == .applications {
            if let current, !filteredApps.contains(current) {
                session.stop(cancelled: false)
                self.current = nil
                findings = Findings()
                selected = []
            }
        } else if !selected.isEmpty {
            selected.formIntersection(visibleResources.filter { $0.blockedReason == nil }.map(\.id))
        }
    }

    func invalidateRulesCache() {
        for search in sessions.values { search.filteredByRules = nil }
    }

    var visibleResources: [Candidate] {
        let raw = findings.items
        var items: [Candidate]
        if rules.isEmpty && rulesError == nil { items = raw }
        else if let cached = session.filteredByRules { items = cached }
        else {
            items = protectedItems(raw, app: current)
            session.filteredByRules = items
        }
        if page.readOnly { return items.map { var item = $0; item.blockedReason = "Только просмотр"; return item } }
        if page == .junk {
            if let profile = activeProfile {
                let excluded = ExclusionPolicy(profile.excludedPaths.map(Exclusion.path))
                let now = Date()
                items = items.filter { profile.matches($0, now: now, exclusions: excluded) }
            }
            items = items.filter(smartFilter.includes)
        }
        if page == .flutter { items = items.filter { $0.cacheGroup == "Flutter и Dart" || $0.title == "Dart Analysis Server" } }
        if page == .xcode { items = items.filter(xcodePane.includes) }
        if page == .android { items = items.filter(androidPane.includes) }
        if page == .simulators, let selectedRuntime { items = items.filter { $0.runtimeID == selectedRuntime } }
        if page == .applications {
            guard currentRunning else { return items }
            return items.map { item in
                var blocked = item
                blocked.blockedReason = item.blockedReason ?? "Запущено"
                return blocked
            }
        }
        if query.isEmpty && !missingOnly && !hideRecent && age == .all { return items }
        let now = Date()
        let searchPath: String?
        if query.hasPrefix("/") || query.hasPrefix("~/") || query == "~" {
            var path = (query as NSString).expandingTildeInPath
            while path.last == "/" && path != "/" { path.removeLast() }
            searchPath = comparisonPath(path)
        } else {
            searchPath = nil
        }
        return items.filter { item in
            (!hideRecent || (item.activity?.days(at: now) ?? 0) >= 7) &&
            age.matches(item.activity, now: now) && (!missingOnly || item.missingRuntime) &&
            matchesSearch(item, path: searchPath)
        }
    }

    private func matchesSearch(_ item: Candidate, path: String?) -> Bool {
        guard !query.isEmpty else { return true }
        if let path {
            func intersects(_ url: URL) -> Bool {
                let candidate = comparisonPath(url.path)
                if page != .junk { return candidate.localizedCaseInsensitiveContains(path) }
                return path == "/" || candidate == path || candidate.hasPrefix(path + "/") || path.hasPrefix(candidate + "/")
            }
            return item.url.map(intersects) == true || item.managedPaths.contains(where: intersects)
        }
        return [item.title, item.subtitle, item.id, item.cacheGroup, item.leftoverID, item.smartSource?.rawValue]
            .contains { $0?.localizedCaseInsensitiveContains(query) == true }
            || item.managedPaths.contains { $0.path.localizedCaseInsensitiveContains(query) }
    }

    func selectVisible(where include: (Candidate) -> Bool) {
        let items = visibleResources.filter { (page != .junk || $0.risk != .permanent) && $0.blockedReason == nil && include($0) }
        selected = selectionIDs(items)
    }

    private func selectionIDs(_ items: [Candidate]) -> Set<String> {
        var ids = Set(items.map(\.id))
        guard let app = current else { return ids }
        if !ids.contains(app.id) { ids.subtract(items.filter(\.requiresBundle).map(\.id)) }
        // A selected profile already covers its cache directories.
        for item in items {
            if let root = item.profileRoot, ids.contains(root.path) { ids.remove(item.id) }
        }
        return ids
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
        guard page.isTool, !changing else { return }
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
        case .simulators, .android, .docker: "Удалить…"
        default: "В Корзину…"
        }
    }
    private var batchTitle: String {
        switch page {
        case .applications:
            guard let current else { return "Очистка данных приложений" }
            let action = selected.contains(current.id) ? "Удаление приложения" : "Очистка данных"
            return "\(action) «\(current.name)»"
        case .simulators: return "Удаление симуляторов Apple"
        case .android: return "Удаление компонентов Android"
        case .docker: return "Удаление образов Docker"
        case .leftovers: return "Остатки приложений"
        case .projects: return "Очистка сборок проектов"
        case .flutter: return "Очистка Flutter и Dart"
        case .xcode: return xcodePane == .runtimes ? "Удаление среды Xcode" : "Очистка Xcode"
        case .tools: return "Очистка инструментов разработки"
        case .caches: return "Очистка кэшей и сборок"
        case .junk:
            let groups = Set(chosen.compactMap(\.junk))
            if chosen.allSatisfy({ $0.junk != nil }), groups.count == 1, let group = groups.first { return "Очистка • " + group.rawValue }
            return "Умная очистка"
        default: return "Перенос в Корзину"
        }
    }

    var selected = Set<String>()
    var history: [Receipt] = []
    var operations: [HistoryOperation] {
        let recorded = Set(history.compactMap(\.batchID))
        let confirmed = reports.filter { !recorded.contains($0.id) }.compactMap(\.confirmedRuntimeRecord)
        return HistoryOperation.group(history + confirmed)
    }
    var reports: [CleanupReport] = []
    var reportsError: String?
    var report: CleanupReport?
    var latest: CleanupReport?
    var focusBatch: UUID?
    var rules: [Exclusion] = []
    var rulesError: String?
    var policy = ExclusionPolicy([])
    var updated: Date? { page == .disk ? nil : session.updated }
    var restoreStates: [UUID: Receipt.RestoreState] = [:]
    let disk = DiskSession()
    func scanning(_ tab: Page) -> Bool { tab == .disk ? disk.busy : session(for: tab).busy }
    func scanningInBackground(_ tab: Page) -> Bool {
        tab != page && session(for: tab) !== session && scanning(tab)
    }
    var busy: Bool { scanning(page) }
    var problem: String? { page == .disk ? disk.problem : session.problem }
    var cancelled: Bool { page != .disk && session.cancelled }
    var stale: Bool { page != .disk && session.stale }
    var changing = false
    var completed = 0
    var batchCount = 0
    var stopRequested = false
    var confirmation = false
    var clearHistory = false
    var message: String?
    var status: String? { didSet { restoredBundle = nil } }
    private(set) var restoredBundle: Receipt?

    private func showRestore(title: String, bundle: Receipt?) {
        status = "Восстановлено • " + title
        if bundle?.bundleID != nil { restoredBundle = bundle }
    }
    private let inventory: Inventory
    private let resources: Resources
    private let startupControl = StartupControl()
    let journal: Journal

    var chosen: [Candidate] {
        visibleResources.filter { (page != .junk || $0.risk != .permanent) && $0.blockedReason == nil && selected.contains($0.id) }
    }
    var filteredApps: [Application] {
        apps.filter { age.matches($0.activity) && (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) ||
            $0.bundleID.localizedCaseInsensitiveContains(query)) }
    }

    init(inventory: Inventory = Inventory(registeredApps: { NSWorkspace.shared.urlsForApplications(withBundleIdentifier: $0) }),
         journal: Journal = Journal(), resources: Resources = Resources()) {
        analytics = Analytics(directory: journal.directory, home: inventory.home)
        self.inventory = inventory
        self.journal = journal
        self.resources = resources
        readRules()
    }

    func stop() {
        guard !changing else { return }
        if page == .disk { disk.stop() }
        else if current != nil {
            // Cancelling component inspection should leave the application list usable.
            session.stop(cancelled: false)
            current = nil
            selected = []
            findings = Findings()
        } else { session.stop() }
    }

    func navigate(_ destination: Page) {
        guard !changing, page != destination else { return }
        if restoredBundle == nil || (destination != .history && destination != .applications) {
            status = nil
        }
        selected = []
        page = destination
        loadIfNeeded()
    }

    func loadIfNeeded() {
        let needsRefresh = session.stale && !session.busy && ![.disk, .settings, .exclusions].contains(page)
        if page != .disk && (!session.started || needsRefresh) { reload() }
    }

    func reload() {
        guard !changing else { return }
        volume = Volume.startup()
        selected = []
        let target = session
        target.stale = false
        findings = Findings()
        switch page {
        case .exclusions: readRules()
        case .settings, .profiles, .changes: break
        case .startup:
            target.start({ [inventory, startupControl] in try inventory.startupItems(control: startupControl) }) { target.publish($0) }
        case .leftovers:
            target.start({ [inventory, journal] in try inventory.leftovers(journal.loadForRestore()) }) { target.publish($0) }
        case .projects:
            projectsRoot = projectFolders
            target.start({ [projectFolders] in
                guard !projectFolders.isEmpty else { return Findings() }
                return try JunkFinder().find(downloads: false, projects: projectFolders, projectsOnly: true)
            }) { target.publish($0) }
        case .tools, .flutter:
            target.start({ [inventory] in try inventory.tools() }) { target.publish($0) }
        case .xcode where xcodePane == .runtimes:
            runtimeReport = nil
            let pending = latest?.pendingRuntime == true ? latest?.id : nil
            target.start({ [resources, journal] in
                let snapshot = try resources.runtimeReport()
                let confirmed = pending.flatMap { try? journal.confirmRuntime(id: $0, using: snapshot) }
                return (snapshot, confirmed)
            }) { report, confirmed in
                self.runtimeReport = report
                if let latest = confirmed, latest.id == self.latest?.id {
                    if self.status == self.latest?.summary { self.status = latest.summary }
                    self.latest = latest
                    if self.report?.id == latest.id { self.report = latest }
                    self.session(for: .history).stale = true
                }
                var results = Findings()
                results.items = report.groups.compactMap(\.removal)
                target.publish(results)
            }
        case .overview, .caches, .xcode:
            cacheSummary = nil
            target.start({ [inventory] in try inventory.caches() }) { result in
                target.publish(result)
                self.updateSummary()
            }
        case .junk:
            scannedDownloads = includeDownloads
            scannedProjects = projectFolders
            scanStep = 0
            scanLabel = "Подготовка"
            let scanner = SmartCleanup(inventory: inventory, resources: resources, journal: journal)
            target.start({ [includeDownloads, projectFolders, weak self] in
                try await scanner.scan(downloads: includeDownloads, projects: projectFolders) { [weak self] step, count, label in
                    await self?.advance(step, count, label)
                }
            }) { target.publish($0) }
        case .disk:
            disk.refresh()
        case .applications:
            refreshRunningApps()
            related.removeAll()
            apps = []
            let previous = current
            current = nil
            target.start({ [inventory] in try inventory.applications() }) { list in
                self.apps = list.filter { !target.removedIDs.contains($0.id) }
                if let previous, let updated = self.apps.first(where: { $0.id == previous.id }),
                   self.page != .applications || self.filteredApps.contains(updated) {
                    self.inspect(updated)
                }
            }
        case .docker:
            target.start({ [resources] in try resources.docker() }) { target.publish($0) }
        case .android:
            target.start({ [resources] in try resources.android() }) { target.publish($0) }
        case .simulators:
            target.start({ [resources] in try resources.simulators(includingActive: true) }) { target.publish($0) }
        case .history:
            target.start({ [journal, resources] in
                let records = try journal.loadForRestore()
                var states: [UUID: Receipt.RestoreState] = [:]
                for record in records where !record.restored && record.trashed != nil {
                    try Task.checkCancellation()
                    states[record.id] = record.restoreState
                }
                do { return (records, states, try journal.reports(history: records, refreshingWith: resources), nil as String?) }
                catch { return (records, states, [], error.localizedDescription) }
            }) { records, states, reports, error in
                self.reports = reports
                if let latest = self.latest, let refreshed = reports.first(where: { $0.id == latest.id }) {
                    self.latest = refreshed
                }
                self.reportsError = error
                self.history = records
                self.restoreStates = states
            }
        }
    }

    func updateSummary() {
        let items = protectedItems(session(for: .caches).findings.items)
        cacheSummary = CacheSection.sections(items.filter { $0.blockedReason == nil })
    }

    func analyze(_ url: URL, newRoot: Bool = false) {
        guard !changing else { return }
        if page != .disk { navigate(.disk) }
        if newRoot { age = .all }
        disk.analyze(url, newRoot: newRoot)
    }

    func chooseProjects() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Добавить папки"
        if panel.runModal() == .OK { updateProjects(projectFolders + panel.urls) }
    }

    func updateProjects(_ urls: [URL]) {
        var seen = Set<String>()
        projectFolders = urls.map { $0.standardizedFileURL }.filter { seen.insert($0.path).inserted }
        UserDefaults.standard.set(projectFolders.map(\.path), forKey: "projectFolders")
        selected = []
        if page == .projects { reload() }
    }

    private func advance(_ step: Int, _ count: Int, _ label: String) {
        guard !Task.isCancelled else { return }
        scanStep = step
        scanCount = count
        scanLabel = label
    }

    func openResource(_ item: Candidate) {
        let destination: Page
        switch item.operation {
        case .runtime:
            xcodePane = .runtimes
            destination = .xcode
        case .simulator: destination = .simulators
        case .android, .sdk: destination = .android
        case .image: destination = .docker
        case .trash: return
        }
        navigate(destination)
        age = .all
        if destination == .simulators { selectedRuntime = nil; missingOnly = false }
        if destination == .android { androidPane = .all }
        query = item.id
        if stale || cancelled { reload() }
    }

    func findOnDisk(_ url: URL) {
        activeProfile = nil
        navigate(.junk)
        selected = []
        smartFilter = .all
        hideRecent = false
        age = .all
        query = comparisonPath(url.path)
        if scopeChanged || cancelled { reload() }
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Сканировать"
        if panel.runModal() == .OK, let url = panel.url { analyze(url, newRoot: true) }
    }

    func selectBundle(_ app: Application) {
        selectVisible { $0.id == app.id }
    }

    var selectableComponents: [Candidate] {
        guard let app = current, !currentRunning, !busy, !changing, rulesError == nil else { return [] }
        let items = visibleResources
        guard items.first?.id == app.id, items.first?.blockedReason == nil else { return [] }
        return items.filter { $0.blockedReason == nil }
    }

    var canSelectAllComponents: Bool {
        let available = selectableComponents
        return available.count > 1 && available.count == visibleResources.count
    }

    func selectAllComponents(availableOnly: Bool = false) {
        let available = selectableComponents
        guard available.count > 1, availableOnly || available.count == visibleResources.count else { return }
        selected = selectionIDs(available)
    }

    func prepareRemoval(_ request: UninstallRequest) {
        guard let app = current, request.app == app, !changing, !busy, !confirmation, rulesError == nil,
              let bundle = findings.items.first, bundle.id == app.id,
              !policy.excludes(bundle, app: app) else { return }
        changing = true
        selected = []
        status = nil
        let savedRules = rules
        session.start(scan: false, { [inventory, journal] in
            do {
                let result = try await request.run(inventory: inventory, exclusions: ExclusionPolicy(savedRules)) {
                    guard try journal.exclusions() == savedRules, try inventory.application(at: app.url) == app,
                          case .trash(_, let expected) = bundle.operation, try Trash().identity(app.url) == expected
                    else { throw HarborError("Приложение или исключения изменились. Обновите список.") }
                }
                return (result as Findings?, nil as String?)
            } catch { return (nil, error.localizedDescription) }
        }) { result, error in
            self.message = error
            self.refreshRunningApps()
            self.changing = false
            if result != nil { self.recentExits[app.bundleID.lowercased()] = nil }
            self.readRules()
            self.related[app] = result
            if let result {
                self.session.publish(result)
                self.selectBundle(app)
            } else {
                self.inspect(app)
            }
        }
    }

    func inspect(_ app: Application, selectDefault: Bool = true) {
        let target = session(for: .applications)
        inspected = app
        target.stop(cancelled: false)
        if page == .applications { selected = [] }
        // A helper can exit while the application list stays open.
        if let result = related[app], !result.items.contains(where: { $0.openComponentName != nil }) {
            target.findings = result
            if selectDefault && page == .applications { selectBundle(app) }
            return
        }
        target.findings = Findings()
        let shared = apps.contains { $0.id != app.id && $0.bundleID.lowercased() == app.bundleID.lowercased() }
        let id = app.bundleID.lowercased()
        let exit = recentExits[id]
        target.start({ [inventory] in
            try await inventory.inspectComponents(of: app, sharedID: shared, exitedAt: exit)
        }) { result in
            guard self.inspected == app else { return }
            if self.recentExits[id] == exit { self.recentExits[id] = nil }
            target.publish(result)
            self.related[app] = target.findings
            if selectDefault && self.page == .applications { self.selectBundle(app) }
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
        guard let item = visibleResources.first(where: { (page != .junk || $0.risk != .permanent) && $0.id == id && $0.blockedReason == nil }) else { return }
        if let app = current, item.requiresBundle, !selected.contains(app.id) { return }
        if let root = item.profileRoot, selected.contains(root.path) { return }
        if !selected.insert(id).inserted {
            selected.remove(id)
            if id == current?.id {
                selected.subtract(findings.items.filter(\.requiresBundle).map(\.id))
            }
        } else if item.includesProfile {
            selected.subtract(findings.items.filter { $0.profileRoot?.path == id }.map(\.id))
        }
    }

    func toggleStartup(_ item: Candidate) {
        guard page == .startup, !changing, !busy, let agent = item.agent else { return }
        status = nil
        changing = true
        session.start(scan: false, { [startupControl, inventory] in
            do {
                try startupControl.toggle(item, home: inventory.home)
                return nil as String?
            } catch { return error.localizedDescription }
        }) { error in
            self.changing = false
            self.message = error
            if error == nil {
                self.status = (agent.enabled ? "Автозапуск выключен • " : "Автозапуск включён • ") + agent.label
            }
            self.reload()
        }
    }

    func perform() {
        let items = chosen
        guard !changing, !page.readOnly, rulesError == nil, !busy, !scopeChanged, !items.isEmpty else { return }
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
        let savedRules = rules
        session.start(scan: false, { [inventory, journal, resources] in
            var report = CleanupReport(items, title: title)
            let free = Volume.startup().free
            do {
                try journal.prepare()
                guard try journal.exclusions() == savedRules else {
                    throw HarborError("Изменились исключения. Проверьте выбор.")
                }
                try journal.saveReport(report)
            } catch {
                let outcome = Outcome(failure: "Операция отменена. \(error.localizedDescription)")
                report.finish(outcome)
                return (outcome, report)
            }
            var result = await Cleanup(resources: resources, inventory: inventory, journal: journal).perform(items, app: app, batchID: report.id,
                exclusions: ExclusionPolicy(savedRules), batchTitle: title, shouldProceed: proceed,
                record: journal.record, systemMove: WorkspaceTrash.move) {
                !NSRunningApplication.runningApplications(withBundleIdentifier: $0.bundleID).isEmpty
            }
            if !result.receipts.isEmpty {
                do { try journal.consolidate(result.receipts) }
                catch { result.failures.append("Ошибка сохранения истории. \(error.localizedDescription)") }
            }
            if let app {
                do { try DockShortcuts.update(after: result, app: app) }
                catch { result.failures.append(error.localizedDescription) }
            }
            report.finish(result)
            if report.runtimeUUID != nil, let snapshot = try? resources.runtimeReport() {
                report.updateRuntime(snapshot)
            }
            report.freeDelta = Volume.startup().free - free
            do { try journal.saveReport(report) }
            catch { report.issues.append("Отчёт не сохранён. \(error.localizedDescription)") }
            return (result, report)
        }) { outcome, report in
            self.changing = false
            self.batchCount = 0
            self.readRules()
            if !outcome.receipts.isEmpty || (report.runtimeUUID != nil && report.success) || report.rows.contains(where: { $0.state == .unknown }) {
                self.recordChanges(outcome)
            } else {
                let log = self.session(for: .history)
                if log.busy { log.stop() }
                log.stale = true
            }
            if report.completed > 0 { self.analytics.options.lastCleanup = Date() }
            self.reports.insert(report, at: 0)
            self.latest = report
            self.status = report.summary
            if report.requiresReview || UserDefaults.standard.bool(forKey: "showReport") { self.report = report }
            self.selected = []
            if let app, self.current == app, !outcome.completedIDs.contains(app.id) {
                // A failed preview or data-only cleanup may invalidate a parent profile.
                self.related[app] = nil
                self.inspect(app, selectDefault: false)
            } else if [.docker, .android, .simulators].contains(self.page) {
                // Refresh even after failed validation: devices can start while
                // reviewing, and deleting an AVD may free its system image.
                self.reload()
            } else if self.page == .xcode && self.xcodePane == .runtimes {
                let devices = self.session(for: .simulators)
                if devices.busy { devices.stop() }
                devices.stale = true
                self.query = ""
                self.reload()
            }
        }
    }

    func openHistory(_ report: CleanupReport) {
        focusBatch = report.id
        session(for: .history).age = .all
        session(for: .history).query = ""
        if page != .history { navigate(.history) }
        if !busy { reload() }
    }

    func restoreFiles(_ plan: FileRestore, selection: Set<UUID>) {
        guard !changing, !selection.isEmpty else { return }
        changing = true
        status = nil
        runRestore(title: "объектов \(selection.count)") { [journal] in
            try plan.perform(selection, journal: journal)
        }
    }

    private func markSnapshotsStale() {
        disk.markStale()
        related.removeAll()
        volume = Volume.startup()
        for (page, search) in sessions where search.started && page != .history {
            search.stale = true
        }
    }

    private func recordChanges(_ outcome: Outcome) {
        markSnapshotsStale()
        let removed = outcome.completedIDs
        for search in sessions.values {
            search.remove(removed)
        }
        if cacheSummary != nil { updateSummary() }
        apps.removeAll { removed.contains($0.id) }
        if let inspected, removed.contains(inspected.id) { self.inspected = nil }
        // A history read started before the operation could overwrite new receipts.
        let log = session(for: .history)
        if log.busy { log.stop() }
        log.stale = true
        history.insert(contentsOf: outcome.receipts, at: 0)
        restoreStates.merge(outcome.restoreStates) { _, latest in latest }
    }

    private func updateProgress(_ index: Int) -> Bool {
        completed = index
        return !stopRequested
    }

    func restoreApplication(_ plan: ApplicationRestore) {
        guard !changing, !plan.pending.isEmpty else { return }
        changing = true
        status = nil
        let bundle = plan.records.first.flatMap { $0.restored ? nil : $0 }
        let title = bundle == nil ? "компоненты • " + plan.bundle.lastPathComponent : plan.bundle.lastPathComponent
        runRestore(title: title, bundle: bundle) { [journal] in
            try plan.perform(journal: journal)
        }
    }

    func runRestore(title: String, bundle: Receipt? = nil, action: @Sendable @escaping () throws -> Void) {
        session.start(scan: false, {
            do { try action(); return "" }
            catch { return error.localizedDescription }
        }) { problem in
            self.changing = false
            self.markSnapshotsStale()
            if problem.isEmpty {
                self.showRestore(title: title, bundle: bundle)
            } else {
                self.message = problem + "\nПроверьте состояние каждого объекта в истории."
            }
            self.reload()
        }
    }

    func restore(_ receipt: Receipt) {
        guard !changing else { return }
        changing = true
        session.start(scan: false, { [journal] in
            var moved = false
            do {
                var history = try journal.loadForRestore()
                guard let index = history.firstIndex(of: receipt) else {
                    throw HarborError("Запись изменилась или больше недоступна. Обновите историю.")
                }
                try Trash().restore(history[index])
                moved = true
                history[index].registerRestoredApplication()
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
            self.markSnapshotsStale()
            self.showRestore(title: receipt.title, bundle: receipt)
        }
    }

    func eraseHistory() {
        guard !changing else { return }
        changing = true
        session.start(scan: false, { [journal] in
            do { try journal.clear(); return "" }
            catch { return error.localizedDescription }
        }) { error in
            self.changing = false
            if error.isEmpty {
                self.history = []
                self.reports = []
                self.latest = nil
                self.reportsError = nil
                self.restoreStates = [:]
                self.session(for: .leftovers).stale = true
                self.session(for: .junk).stale = true
                self.status = nil
            } else {
                self.message = error
                self.reload()
            }
        }
    }
}
