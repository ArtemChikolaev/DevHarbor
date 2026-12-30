import Foundation
import CoreServices

package struct Inventory: Sendable {
    package let home: URL
    private let meter: any Measuring
    private let trash: any Recycling
    private let roots: [URL]
    private let registeredApps: @Sendable (String) -> [URL]

    package init(home: URL = .homeDirectory, meter: any Measuring = DiskScanner(),
                 trash: any Recycling = Trash(), roots: [URL]? = nil,
                 registeredApps: @escaping @Sendable (String) -> [URL] = { _ in [] }) {
        self.registeredApps = registeredApps
        self.home = home
        self.meter = meter
        self.trash = trash
        self.roots = roots ?? [URL(filePath: "/Applications"), home.appending(path: "Applications")]
    }

    struct Rule: Sendable {
        let path: String
        let title: String
        let note: String
        let icon: String
        var group: String?
        var risk: Risk = .cache
        var includeWithApp: Bool

        init(_ path: String, _ title: String, _ note: String, _ icon: String, _ risk: Risk = .cache,
             group: String? = nil, includeWithApp: Bool = false) {
            self.includeWithApp = includeWithApp
            self.path = path
            self.title = title
            self.note = note
            self.icon = icon
            self.risk = risk
            self.group = group
        }
    }

    private static let packageRules = [
        Rule("Library/Caches/org.swift.swiftpm", "Swift Package Manager", "SwiftPM может повторно скачать пакеты", "swift"),
        Rule("Library/Caches/Homebrew", "Homebrew", "Пакеты придётся скачать заново", "shippingbox.fill"),
        Rule("Library/Caches/pip", "Python · pip", "pip заново скачает пакеты или соберёт wheel", "shippingbox.fill"),
        Rule("Library/Caches/uv", "Python · uv", "uv повторно скачает или соберёт пакеты", "shippingbox.fill"),
        Rule("Library/Caches/Yarn", "Yarn", "Yarn может заново скачать зависимости", "shippingbox.fill"),
        Rule(".npm/_cacache", "Node.js · npm", "npm может повторно скачать пакеты", "cube.fill"),
        Rule("Library/Caches/go-build", "Go", "Следующая сборка Go займёт больше времени", "hammer.fill"),
        Rule(".cargo/registry/cache", "Rust · Cargo", "Cargo потребуется сеть для загрузки пакетов", "shippingbox.fill"),
        Rule(".gradle/caches", "Gradle", "Сборка без сети может перестать работать", "square.stack.3d.up.fill", .data),
        Rule("Library/Caches/CocoaPods", "CocoaPods", "CocoaPods заново загрузит зависимости", "cube.fill"),
    ]

    static var packageCaches: [(path: String, title: String, risk: Risk)] {
        packageRules.map { ($0.path, $0.title, $0.risk) }
    }

    // A directory can be offered under different names on several pages.
    // Attach every applicable exclusion before any scan skips duplicates.
    static func sharedCategories(_ path: String) -> Set<String> {
        var groups = Set<String>()
        if path.hasPrefix("Library/Caches/") { groups.insert(JunkKind.caches.rawValue) }
        if path.hasPrefix("Library/Logs/") {
            groups.insert(JunkKind.logs.rawValue)
            groups.insert(JunkKind.reports.rawValue)
        }
        if packageRules.contains(where: { $0.path == path }) { groups.insert(JunkKind.packages.rawValue) }
        if let group = DeveloperTools.fixed.first(where: { $0.path == path })?.group { groups.insert(group) }
        if path.hasPrefix(DeveloperTools.wrappers + "/gradle-") {
            groups.formUnion([DeveloperTools.wrapperGroup, gradleGroup])
        }
        if path.hasPrefix("Library/Developer/Xcode/DerivedData/") {
            groups.formUnion([JunkKind.derived.rawValue, derivedGroup])
        }
        return groups
    }

    private static let gradleGroup = "Gradle · Дистрибутивы"
    private static let derivedGroup = "Xcode · Derived Data"

    private static let rules = packageRules + [
        Rule("Library/Developer/Xcode/DerivedData", derivedGroup, "Индексы пересоздадутся при следующей сборке", "hammer.fill"),
        Rule("Library/Caches/com.apple.dt.Xcode", "Xcode", "IDE пересоздаст кэш при запуске", "hammer.fill"),
        Rule("Library/Logs/CoreSimulator", "Simulator · Логи", "Исчезнут журналы для диагностики", "iphone"),
        Rule(".npm/_logs", "Node.js · Логи", "Исчезнет история ошибок npm", "doc.text.fill"),
        Rule(DeveloperTools.wrappers, gradleGroup, "Gradle Wrapper заново скачает дистрибутивы", "shippingbox.fill", .data),
        Rule("Library/Caches/JetBrains", "JetBrains", "Можно потерять локальную историю IDE", "terminal.fill", .data),
        Rule("Library/Logs/JetBrains", "JetBrains · Логи", "Исчезнут журналы для диагностики", "doc.text.fill"),
        Rule("Library/Caches/Google/AndroidStudio", "Android Studio", "IDE пересоздаст кэш при запуске", "terminal.fill", .data),
        Rule("Library/Application Support/Code/Cache", "VS Code", "Редактор пересоздаст временные файлы", "chevron.left.forwardslash.chevron.right"),
        Rule("Library/Application Support/Code/CachedExtensionVSIXs", "VS Code · Расширения", "Удалятся архивы VSIX, установленные расширения останутся", "puzzlepiece.extension.fill")
    ]

    private static let splitPaths: Set<String> = [
        "Library/Application Support/Code/CachedExtensionVSIXs",
        "Library/Developer/Xcode/DerivedData", ".gradle/wrapper/dists"
    ]

    static func knownCache(_ url: URL, home: URL) -> Bool {
        XcodeFiles.kind(url, home: home) != nil || CachePolicy.isDerived(url, home: home) || DeveloperTools.known(url, home: home) || rules.contains { rule in
            let root = home.appending(path: rule.path).path
            return root == url.path || (splitPaths.contains(rule.path) && root == url.deletingLastPathComponent().path)
        }
    }

    private func cacheAssessment(_ url: URL, scan: Scan, uninstall: Bool,
                                 absentOwner: String?) -> CachePolicy.Assessment? {
        guard url.deletingLastPathComponent().path == home.appending(path: "Library/Caches").path else { return nil }
        guard scan.isDirectory else { return CachePolicy.Assessment() }
        // Only the dedicated updater directory of a verified absent app qualifies.
        // An ordinary app cache containing an Updates folder may hold unrelated data.
        let shipIt = absentOwner.map { url.lastPathComponent == $0 + ".ShipIt" } ?? false
        if shipIt && scan.containsSpecialEntries { return .init(blockedReason: "Ссылки или специальные файлы") }
        return CachePolicy.assess(url, uninstallScan: uninstall ? scan : nil, orphanedShipIt: shipIt)
    }

    private func collect(_ rules: [Rule], uninstallID: String? = nil, open: OpenFiles? = nil,
                         absentOwner: String? = nil) throws -> Findings {
        let uninstall = uninstallID != nil
        let scanner: any Measuring = open.map { DiskScanner(checking: $0) } ?? meter
        var result = Findings()
        var seen = Set<Identity>()
        for rule in rules {
            try Task.checkCancellation()
            let url = home.appending(path: rule.path)
            var info = stat()
            if lstat(url.path, &info) != 0 && errno == ENOENT { continue }
            do {
                let key = try trash.identity(url)
                guard seen.insert(key).inserted else { continue }
                let scan = try scanner.size(url)
                guard scan.skipped == 0 else { throw HarborError("Часть файлов недоступна.") }
                if scan.bytes > 0 || uninstall {
                    var risk = rule.risk
                    let cache = cacheAssessment(url, scan: scan, uninstall: uninstall, absentOwner: absentOwner)
                    if uninstall, cache?.blockedReason == CachePolicy.profileBlock, !scan.containsSpecialEntries {
                        let exact = url.lastPathComponent == uninstallID
                        let parts = try profileCaches(in: url, identity: key, scan: scan, scanner: scanner,
                                                      exact: exact)
                        result.items += parts
                        // Name-only matches must never authorize removal of a profile.
                        if exact {
                            result.items.append(Candidate(title: "Кэш и профиль", subtitle: "Вся папка, включая сеансы и данные сайтов",
                                                          icon: rule.icon, bytes: scan.bytes, risk: .data,
                                                          operation: .trash(url, key), mergedCategories: Self.sharedCategories(rule.path),
                                                          includesProfile: true, activity: scan.activity, blockedReason: scan.cleanupBlock,
                                                          openComponentName: scan.firstOpenName, openPIDs: scan.openPIDs,
                                                          revision: scan.revision))
                            continue
                        }
                    }
                    var include = rule.includeWithApp
                    if CachePolicy.isDerived(url, home: home) { risk = CachePolicy.derivedData(url) }
                    if rule.includeWithApp, let cache {
                        include = uninstall ? cache.recognized : CachePolicy.application(url) == .cache
                        if risk == .cache && !include { risk = .review }
                    }
                    let note = risk == .review && rule.risk == .cache ? "Проверьте содержимое вручную" : rule.note
                    let block = scan.cleanupBlock ?? cache?.blockedReason
                    result.items.append(Candidate(title: rule.title, subtitle: note, icon: rule.icon,
                                                  bytes: scan.bytes, risk: risk, operation: .trash(url, key),
                                                  leftoverID: absentOwner, mergedCategories: Self.sharedCategories(rule.path),
                                                  activity: .modified(scan.newestModification),
                                                  cacheGroup: rule.group, includeWithApp: include && block == nil,
                                                  blockedReason: block,
                                                  openComponentName: uninstall ? scan.firstOpenName : nil,
                                                  openPIDs: scan.openPIDs,
                                                  xcodeKind: XcodeFiles.kind(url, home: home),
                                                  preferenceRevision: uninstall && !scan.isDirectory ?
                                                    PreferenceRevision(url, home: home, revision: scan.revision) : nil,
                                                  revision: scan.revision))
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                result.notes.append("Пропущено \(rule.path) • \(error.localizedDescription)")
            }
        }
        result.items.sort { ($0.bytes ?? 0) > ($1.bytes ?? 0) }
        return result
    }

    private func profileCaches(in root: URL, identity: Identity, scan: Scan, scanner: any Measuring,
                               exact: Bool) throws -> [Candidate] {
        guard scan.cleanupBlock == nil else { return [] }
        let media = try exact ? CachePolicy.spotifyMediaCache(in: root) : nil
        var folders = CachePolicy.webCaches(in: root)
        if let media { folders.append(media) }
        return try folders.compactMap { folder in
            let key = try trash.identity(folder)
            let part = try scanner.size(folder)
            guard part.bytes > 0, part.isDirectory, part.cleanupBlock == nil, !part.containsSpecialEntries else { return nil }
            let title = folder == media ? "Медиакэш Spotify" : "Веб-кэш · " + folder.lastPathComponent
            let path = String(folder.path.dropFirst(root.path.count + 1))
            return Candidate(title: title, subtitle: root.lastPathComponent + "/" + path, icon: "internaldrive.fill",
                             bytes: part.bytes, risk: exact ? .cache : .possible, operation: .trash(folder, key),
                             mergedCategories: [JunkKind.caches.rawValue], profileRoot: root, profileIdentity: identity,
                             activity: part.activity, includeWithApp: true, revision: part.revision)
        }
    }

    package func tools() throws -> Findings {
        let open = try OpenFiles()
        var result = try collect(DeveloperTools.rules(home: home), open: open)
        for i in result.items.indices {
            if let url = result.items[i].url, result.items[i].blockedReason == nil {
                result.items[i].blockedReason = DeveloperTools.blocked(url, home: home, open: open)
            }
        }
        return result
    }

    package func caches(skipping measured: Set<String> = []) throws -> Findings {
        var rules: [Rule] = []
        var notes: [String] = []
        rules += try XcodeFiles.rules(home: home, notes: &notes)
        for rule in Self.rules {
            let folder = home.appending(path: rule.path)
            guard Self.splitPaths.contains(rule.path) else { rules.append(rule); continue }
            guard (try? trash.identity(folder)) != nil,
                  let files = try? FileManager.default.contentsOfDirectory(
                    at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles
                  ) else {
                if FileManager.default.fileExists(atPath: folder.path) {
                    notes.append("Пропущено \(folder.lastPathComponent) • ссылка или нет доступа.")
                }
                continue
            }
            for file in files {
                let name = file.lastPathComponent
                let directory = (try? file.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory
                if rule.path.hasSuffix("CachedExtensionVSIXs") {
                    guard directory == false, !name.hasSuffix(".json") else { continue }
                } else if directory != true { continue }
                let products = rule.path.hasSuffix("/DerivedData") ? CachePolicy.splitProducts(in: folder.appending(component: name)) : []
                if products.isEmpty {
                    rules.append(Rule(rule.path + "/" + name, name, rule.note, rule.icon, rule.risk, group: rule.title))
                } else {
                    for product in products {
                        let part = product.lastPathComponent
                        rules.append(Rule(rule.path + "/" + name + "/" + part, name + " · " + part,
                                          "Исходники и зависимости сохранятся", rule.icon, group: rule.title))
                    }
                }
            }
        }
        var result = try collect(rules.filter { !measured.contains(home.appending(path: $0.path).path) }, open: OpenFiles())
        result.notes += notes
        return result
    }

    func linkedServices(_ app: Application) -> [URL] { Installation.services(for: app, home: home) }

    func revalidateJunk(_ item: Candidate, open: OpenFiles?) throws {
        try JunkFinder(home: home).revalidate(item, open: open)
    }

    func isCache(_ url: URL) -> Bool { Self.knownCache(url, home: home) }

    func checkContents(_ item: Candidate, at url: URL, open: OpenFiles, uninstall: Bool = false,
                       retryBusy: Bool = true, absentOwner: String? = nil) throws {
        guard case .trash(_, let expected) = item.operation, try trash.identity(url) == expected else {
            throw HarborError("Объект изменился. Обновите список.")
        }
        if DeveloperTools.known(url, home: home), let reason = DeveloperTools.blocked(url, home: home, open: open) {
            throw HarborError(reason)
        }
        let scanner = DiskScanner(checking: open)
        let scan = try scanner.size(url)
        let cache = cacheAssessment(url, scan: scan, uninstall: uninstall, absentOwner: absentOwner)
        let profileAllowed = uninstall && item.includesProfile && !scan.containsSpecialEntries &&
            cache?.blockedReason == CachePolicy.profileBlock
        if let reason = scan.cleanupBlock ?? (profileAllowed ? nil : cache?.blockedReason) {
            if reason == "Используется", let file = scan.firstOpenName {
                if uninstall && retryBusy {
                    try Task.checkCancellation()
                    return try checkContents(item, at: url, open: OpenFiles(forUninstall: true),
                                             uninstall: true, retryBusy: false)
                }
                throw HarborError("Файл «\(file)» используется. Закройте программу, которая его открыла.")
            }
            throw HarborError(reason)
        }
        if let root = item.profileRoot {
            guard uninstall, try trash.identity(root) == item.profileIdentity, url.path.hasPrefix(root.path + "/"),
                  CachePolicy.protection(root) == CachePolicy.profileBlock else {
                throw HarborError("Папка профиля изменилась. Обновите список.")
            }
            // A sibling cache may already be in the Trash. Check the profile
            // for new open files and links, and the selected subtree for changes.
            let profile = try scanner.size(root)
            if let reason = profile.cleanupBlock { throw HarborError(reason) }
            guard !profile.containsSpecialEntries,
                  try url.path != root.appending(component: "Data").path || CachePolicy.spotifyMediaCache(in: root)?.path == url.path
            else { throw HarborError("Содержимое кэша изменилось. Обновите список.") }
        }
        let unchanged: Bool
        if uninstall, let preferences = item.preferenceRevision {
            unchanged = PreferenceRevision(url, home: home, revision: scan.revision) == preferences
        } else {
            unchanged = scan.revision == item.revision
        }
        guard !CachePolicy.isDerived(url, home: home) ||
                (item.risk == CachePolicy.derivedData(url) && CachePolicy.splitProducts(in: url).isEmpty),
              !item.includeWithApp || cache == nil ||
                (uninstall ? cache?.recognized == true : CachePolicy.application(url) == .cache),
              unchanged, scan.bytes == item.bytes,
              Activity.modified(scan.newestModification) == item.activity else {
            throw HarborError("Содержимое изменилось. Проверьте список перед повторной попыткой.")
        }
    }

    private func scanApplications() throws -> (apps: [Application], incomplete: Bool) {
        var apps: [Application] = []
        var incomplete = false
        var folders = roots
        while let folder = folders.popLast() {
            try Task.checkCancellation()
            var info = stat()
            if lstat(folder.path, &info) != 0 && errno == ENOENT { continue }
            guard (try? trash.identity(folder)) != nil else { incomplete = true; continue }
            let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]
            guard let urls = try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: keys
            ) else { incomplete = true; continue }
            for child in urls {
                try Task.checkCancellation()
                guard let values = try? child.resourceValues(forKeys: Set(keys)) else { incomplete = true; continue }
                guard values.isDirectory == true, values.isSymbolicLink != true else { continue }
                // Preserve the root spelling. Directory enumeration can rewrite /var to /private/var.
                let url = folder.appending(component: child.lastPathComponent, directoryHint: .isDirectory)
                if url.pathExtension.lowercased() == "app" {
                    if let app = try? application(at: url) { apps.append(app) }
                    else {
                        let plist = url.appending(path: "Contents/Info.plist").path
                        if access(plist, R_OK) != 0 && errno != ENOENT { incomplete = true }
                    }
                } else if values.isPackage != true {
                    folders.append(url)
                }
            }
        }
        return (apps, incomplete)
    }

    package func applications() throws -> [Application] {
        try scanApplications().apps.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    package func sharedDataBlock(_ app: Application) throws -> String? {
        let result = try scanApplications()
        let key = try trash.identity(app.url)
        let duplicate = result.apps.contains { $0.id != app.id && $0.bundleID.lowercased() == app.bundleID.lowercased() }
        if duplicate || registeredApps(app.bundleID).contains(where: { url in
            guard url.isFileURL, !url.pathComponents.contains(".Trash"), !url.pathComponents.contains(".Trashes"),
                  let other = try? trash.identity(url.resolvingSymlinksInPath()) else { return false }
            return other != key
        }) {
            return "Есть другие копии приложения с этим идентификатором. Общие данные исключены."
        }
        return result.incomplete ? "Не все папки приложений доступны. Общие данные исключены." : nil
    }

    package func application(at url: URL) throws -> Application {
        guard url.pathExtension.lowercased() == "app",
              roots.contains(where: { url.path.hasPrefix($0.path + "/") }),
              !url.deletingLastPathComponent().path.lowercased().contains(".app/"),
              !url.deletingLastPathComponent().path.lowercased().hasSuffix(".app"),
              let data = try? Data(contentsOf: url.appending(path: "Contents/Info.plist")),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let id = plist["CFBundleIdentifier"] as? String,
              id.range(of: #"^[a-zA-Z0-9_-]+(\.[a-zA-Z0-9_-]+)+\z"#, options: .regularExpression) != nil,
              !id.lowercased().hasPrefix("com.apple."),
              id.lowercased() != "com.artemchikolaev.devharbor", url.path != Bundle.main.bundleURL.path
        else { throw HarborError("Выберите стороннее приложение из /Applications или ~/Applications.") }
        _ = try trash.identity(url)
        let lastUse = MDItemCreate(nil, url.path as CFString).flatMap {
            MDItemCopyAttribute($0, kMDItemLastUsedDate) as? Date
        }
        let activity = lastUse.map { Activity($0, source: .usage) }
            ?? (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                .map { Activity($0, source: .modified) }
        return Application(url: url, name: url.deletingPathExtension().lastPathComponent,
                           bundleName: plist["CFBundleName"] as? String,
                           bundleID: id, version: plist["CFBundleShortVersionString"] as? String ?? "", activity: activity)
    }

    package func related(to app: Application, sharedID: Bool, previousHelpers: [UninstallHelper] = []) throws -> Findings {
        guard try application(at: app.url) == app else { throw HarborError("Приложение изменилось.") }
        let key = try trash.identity(app.url)
        let block = try sharedID ? "Есть другие копии с этим идентификатором. Общие данные исключены." : sharedDataBlock(app)
        // A bundled worker may only have its executable open, with no files in Library.
        let open = try block == nil ? OpenFiles(forUninstall: true) : nil
        let scanner: any Measuring = open.map { DiskScanner(checking: $0) } ?? meter
        let size = try scanner.size(app.url)
        guard size.skipped == 0 else { throw HarborError("Нет доступа к части пакета.") }
        let bundle = Candidate(title: app.url.lastPathComponent, subtitle: "Пакет приложения",
                               icon: "app.dashed", bytes: size.bytes, risk: .data, operation: .trash(app.url, key),
                               activity: app.activity, includeWithApp: true,
                               blockedReason: size.containsDockerDisk ? "Диск Docker" : nil,
                               openPIDs: size.openPIDs, revision: size.revision)
        var result = Findings()
        if let block {
            result.notes.append(block)
        } else {
            let id = app.bundleID
            var rules = Self.dataRules(id)
            if let package = Installation.packageID(for: app) {
                rules.append(Rule("Library/Preferences/\(package).plist", "Настройки установщика", package,
                                  "slider.horizontal.3", .possible))
                rules.append(Rule("Library/Caches/\(package)", "Кэш установщика", package, "archivebox", .possible))
                let parts = package.split(separator: ".")
                if parts.count == 3, let first = parts.first, let last = parts.last, last.count > 2 {
                    rules.append(Rule("Library/Caches/\(last).\(first.uppercased())/\(last)", "Кэш приложения",
                                      package, "archivebox", .possible))
                }
            }
            for name in [app.name, app.bundleName].compactMap({ $0 }) {
                guard name.count > 2, !name.hasPrefix("."), !name.contains("/"),
                      name.rangeOfCharacter(from: .controlCharacters) == nil,
                      !name.lowercased().hasPrefix("com.apple"),
                      !["apple", "devharbor"].contains(name.lowercased()) else { continue }
                for area in ["Application Support", "Caches", "Logs"] {
                    let cache = area == "Caches"
                    rules.append(Rule("Library/\(area)/\(name)", cache ? "Кэш \(name)" : area, "Проверьте владельца папки",
                                      "folder.badge.questionmark", .possible, includeWithApp: cache))
                }
            }
            result = try collect(rules, uninstallID: app.bundleID, open: open)
        }
        for file in block != nil ? [] : linkedServices(app) {
            guard let key = try? trash.identity(file), let size = try? meter.size(file) else { continue }
            result.items.insert(Candidate(title: file.lastPathComponent, subtitle: "Служба может работать до перезагрузки",
                                          icon: "gearshape.2", bytes: size.bytes, risk: .service,
                                          operation: .trash(file, key), activity: .modified(size.newestModification),
                                          revision: size.revision), at: 0)
        }
        result.items.insert(bundle, at: 0)
        let helpers = helpers(for: app, items: result.items, previous: previousHelpers)
        for index in result.items.indices where !result.items[index].openPIDs.isEmpty {
            let pids = result.items[index].openPIDs
            result.items[index].openHelpers = helpers.filter { pids.contains($0.id) }
        }
        if let helper = result.items[0].openHelpers.first, bundle.blockedReason == nil {
            result.items[0].blockedReason = "Используется"
            result.items[0].openComponentName = helper.executable.lastPathComponent
        }
        return result
    }
}

extension Inventory {
    private static func dataRules(_ id: String) -> [Rule] {
        [
            Rule("Library/Caches/\(id)", "Кэш", id, "internaldrive.fill", includeWithApp: true),
            Rule("Library/Caches/\(id).ShipIt", "Кэш обновлений", id, "arrow.down.circle.fill"),
            Rule("Library/Preferences/\(id).plist", "Настройки", id, "slider.horizontal.3", .data, includeWithApp: true),
            Rule("Library/Application Support/\(id)", "Данные приложения", id, "folder.fill", .data),
            Rule("Library/Containers/\(id)", "Контейнер", "Может содержать документы", "shippingbox.fill", .data),
            Rule("Library/HTTPStorages/\(id)", "HTTP-хранилище", id, "network", .data),
            Rule("Library/HTTPStorages/\(id).binarycookies", "Файлы cookie", id, "network", .data),
            Rule("Library/Cookies/\(id).binarycookies", "Файлы cookie", id, "network", .data),
            Rule("Library/WebKit/\(id)", "Данные WebKit", id, "globe", .data),
            Rule("Library/Logs/\(id)", "Журналы", id, "doc.text.fill", includeWithApp: true),
            Rule("Library/Saved Application State/\(id).savedState", "Состояние окон", id, "macwindow", .data),
            Rule("Library/Application Scripts/\(id)", "Сценарии", id, "terminal.fill", .data)
        ]
    }

    package func leftovers(_ history: [Receipt]) throws -> Findings {
        var result = Findings()
        let ids = try absentOwners(history)
        guard !ids.isEmpty else { return result }
        result.notes = ["Проверяются удаления с версии 1.1.0. Совпадение ID не подтверждает, что данные больше не нужны."]
        let open = try OpenFiles()
        for id in ids {
            let matches = try collect(Self.dataRules(id), open: open, absentOwner: id)
            result.items += matches.items
            result.notes += matches.notes
        }
        return result
    }

    private func absentOwners(_ history: [Receipt]) throws -> [String] {
        let ids = Set(history.filter { !$0.restored && $0.original?.pathExtension == "app" }.compactMap(\.bundleID))
        guard !ids.isEmpty else { return [] }
        let installed = try scanApplications()
        guard !installed.incomplete else {
            throw HarborError("Проверены не все папки приложений. Поиск приостановлен.")
        }
        let known = Set(installed.apps.map { $0.bundleID.lowercased() })
        var seen = Set<String>()
        var absent: [String] = []
        for id in ids.sorted() {
            try Task.checkCancellation()
            guard id.range(of: #"^[a-zA-Z0-9_-]+(\.[a-zA-Z0-9_-]+)+$"#, options: .regularExpression) != nil,
                  !id.lowercased().hasPrefix("com.apple."), !known.contains(id.lowercased()),
                  seen.insert(id.lowercased()).inserted,
                  !registeredApps(id).contains(where: {
                      !$0.pathComponents.contains(".Trash") && !$0.pathComponents.contains(".Trashes") &&
                      FileManager.default.fileExists(atPath: $0.path)
                  }) else { continue }
            absent.append(id)
        }
        return absent
    }

    func verifyLeftover(_ item: Candidate, owner: String, history: [Receipt]) throws {
        let records = history.filter { $0.bundleID == owner }
        guard !records.isEmpty, let url = item.url,
              Self.dataRules(owner).contains(where: { home.appending(path: $0.path).path == item.id }),
              try absentOwners(records).contains(owner) else {
            throw HarborError("Не удалось подтвердить отсутствие приложения \(owner). Обновите результаты.")
        }
        try checkContents(item, at: url, open: OpenFiles(), absentOwner: owner)
    }

    package func startupItems(control: StartupControl = StartupControl()) throws -> Findings {
        var result = Findings()
        let overrides: [String: Bool]?
        do { overrides = try control.overrides() }
        catch {
            try Task.checkCancellation()
            overrides = nil
            result.notes.append(error.localizedDescription)
        }
        for folder in [home.appending(path: "Library/LaunchAgents"), URL(filePath: "/Library/LaunchAgents"),
                       URL(filePath: "/Library/LaunchDaemons")] {
            try Task.checkCancellation()
            guard FileManager.default.fileExists(atPath: folder.path) else { continue }
            guard (try? trash.identity(folder)) != nil,
                  let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            else { result.notes.append("Нет доступа • " + folder.path); continue }
            for entry in files.sorted(by: { $0.path < $1.path }) where entry.pathExtension == "plist" {
                let url = folder.appending(component: entry.lastPathComponent)
                try Task.checkCancellation()
                var info = stat()
                guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                      let key = try? trash.identity(url) else { continue }
                let owner: String
                if let path = Installation.program(in: url) {
                    if let boundary = path.range(of: ".app/Contents/") {
                        let bundle = URL(filePath: String(path[..<boundary.lowerBound]) + ".app")
                        owner = "Приложение • " + bundle.lastPathComponent
                    } else { owner = "Программа • " + path }
                } else { owner = "Приложение не определено" }
                result.items.append(Candidate(title: url.lastPathComponent, subtitle: owner, icon: "gearshape",
                                              bytes: info.st_size, risk: .service, operation: .trash(url, key),
                                              agent: overrides.flatMap { control.agent(url, home: home, overrides: $0) },
                                              activity: .modified(info.st_mtimespec.tv_sec), blockedReason: "Только просмотр"))
            }
        }
        return result
    }
}
