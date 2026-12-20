import Foundation

package struct Inventory: Sendable {
    private let home: URL
    private let meter: any Measuring
    private let trash: any Recycling
    private let roots: [URL]

    package init(home: URL = .homeDirectory, meter: any Measuring = DiskScanner(),
                 trash: any Recycling = Trash(), roots: [URL]? = nil) {
        self.home = home
        self.meter = meter
        self.trash = trash
        self.roots = roots ?? [URL(filePath: "/Applications"), home.appending(path: "Applications")]
    }

    private struct Rule {
        let path: String
        let title: String
        let note: String
        let icon: String
        var risk: Risk = .cache

        init(_ path: String, _ title: String, _ note: String, _ icon: String, _ risk: Risk = .cache) {
            self.path = path
            self.title = title
            self.note = note
            self.icon = icon
            self.risk = risk
        }
    }

    private static let rules = [
        Rule("Library/Developer/Xcode/DerivedData", "Xcode · Derived Data", "Индексы и результаты сборки", "hammer.fill"),
        Rule("Library/Developer/Xcode/iOS DeviceSupport", "Xcode · Device Support", "Символы отладки устройств", "iphone", .data),
        Rule("Library/Developer/Xcode/Archives", "Xcode · Архивы", "Сборки и dSYM могут быть уникальны", "archivebox.fill", .data),
        Rule("Library/Caches/com.apple.dt.Xcode", "Xcode", "Временные файлы IDE", "hammer.fill"),
        Rule("Library/Caches/org.swift.swiftpm", "Swift Package Manager", "Кэш пакетов Swift", "swift"),
        Rule("Library/Logs/CoreSimulator", "Simulator · Логи", "Журналы симуляторов", "iphone"),
        Rule("Library/Caches/Homebrew", "Homebrew", "Загруженные пакеты", "shippingbox.fill"),
        Rule("Library/Caches/pip", "Python · pip", "Кэш пакетов и файлов wheel", "shippingbox.fill"),
        Rule("Library/Caches/uv", "Python · uv", "Кэш пакетов и сборок", "shippingbox.fill"),
        Rule("Library/Caches/Yarn", "Yarn", "Кэш зависимостей", "shippingbox.fill"),
        Rule(".npm/_cacache", "Node.js · npm", "Кэш загруженных пакетов", "cube.fill"),
        Rule(".npm/_logs", "Node.js · Логи", "Журналы npm", "doc.text.fill"),
        Rule("Library/Caches/go-build", "Go", "Результаты сборки", "hammer.fill"),
        Rule(".cargo/registry/cache", "Rust · Cargo", "Архивы пакетов", "shippingbox.fill"),
        Rule(".gradle/caches", "Gradle", "Кэш сборок и зависимостей", "square.stack.3d.up.fill", .data),
        Rule(".gradle/wrapper/dists", "Gradle · Дистрибутивы", "Версии Gradle для проектов", "shippingbox.fill", .data),
        Rule("Library/Caches/CocoaPods", "CocoaPods", "Загруженные зависимости", "cube.fill"),
        Rule("Library/Caches/JetBrains", "JetBrains", "Индексы и локальная история IDE", "terminal.fill", .data),
        Rule("Library/Logs/JetBrains", "JetBrains · Логи", "Журналы IDE", "doc.text.fill"),
        Rule("Library/Caches/Google/AndroidStudio", "Android Studio", "Временные файлы IDE", "terminal.fill", .data),
        Rule("Library/Application Support/Code/Cache", "VS Code", "Временные файлы редактора", "chevron.left.forwardslash.chevron.right"),
        Rule("Library/Application Support/Code/CachedExtensionVSIXs", "VS Code · Расширения", "Загруженные архивы", "puzzlepiece.extension.fill")
    ]

    static func knownCache(_ url: URL, home: URL) -> Bool {
        rules.contains { home.appending(path: $0.path).path == url.path }
    }

    private func collect(_ rules: [Rule], includeEmpty: Bool = false) throws -> Findings {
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
                let scan = try meter.size(url)
                guard scan.skipped == 0 else { throw HarborError("Часть файлов недоступна.") }
                if scan.bytes > 0 || includeEmpty {
                    result.items.append(Candidate(title: rule.title, subtitle: rule.note, icon: rule.icon,
                                                  bytes: scan.bytes, risk: rule.risk, operation: .trash(url, key)))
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

    package func caches() throws -> Findings { try collect(Self.rules) }

    package func applications() throws -> [Application] {
        var apps: [Application] = []
        func visit(_ folder: URL, level: Int) throws {
            let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]
            guard let urls = try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
            ) else { return }
            for child in urls {
                try Task.checkCancellation()
                guard let values = try? child.resourceValues(forKeys: Set(keys)),
                      values.isDirectory == true, values.isSymbolicLink != true else { continue }
                // Preserve the root spelling. Directory enumeration can rewrite /var to /private/var.
                let url = folder.appending(component: child.lastPathComponent, directoryHint: .isDirectory)
                if url.pathExtension.lowercased() == "app" {
                    if let app = try? application(at: url) { apps.append(app) }
                } else if level < 2 && values.isPackage != true {
                    try visit(url, level: level + 1)
                }
            }
        }
        for root in roots { try visit(root, level: 0) }
        return apps.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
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
        return Application(url: url, name: url.deletingPathExtension().lastPathComponent,
                           bundleName: plist["CFBundleName"] as? String,
                           bundleID: id, version: plist["CFBundleShortVersionString"] as? String ?? "")
    }

    package func related(to app: Application, sharedID: Bool) throws -> Findings {
        guard try application(at: app.url) == app else { throw HarborError("Приложение изменилось.") }
        let key = try trash.identity(app.url)
        let size = try meter.size(app.url)
        guard size.skipped == 0 else { throw HarborError("Нет доступа к части пакета.") }
        let bundle = Candidate(title: app.url.lastPathComponent, subtitle: "Пакет приложения",
                               icon: "app.dashed", bytes: size.bytes, risk: .data, operation: .trash(app.url, key))
        var result = Findings()
        if sharedID {
            result.notes.append("Есть другие копии с этим идентификатором. Общие данные исключены.")
        } else {
            let id = app.bundleID
            var rules = [
                Rule("Library/Caches/\(id)", "Кэш", id, "internaldrive.fill"),
                Rule("Library/Caches/\(id).ShipIt", "Кэш обновлений", id, "arrow.down.circle.fill"),
                Rule("Library/Preferences/\(id).plist", "Настройки", id, "slider.horizontal.3", .data),
                Rule("Library/Application Support/\(id)", "Данные приложения", id, "folder.fill", .data),
                Rule("Library/Containers/\(id)", "Контейнер", "Может содержать документы", "shippingbox.fill", .data),
                Rule("Library/HTTPStorages/\(id)", "HTTP-хранилище", id, "network", .data),
                Rule("Library/HTTPStorages/\(id).binarycookies", "Файлы cookie", id, "network", .data),
                Rule("Library/Cookies/\(id).binarycookies", "Файлы cookie", id, "network", .data),
                Rule("Library/WebKit/\(id)", "Данные WebKit", id, "globe", .data),
                Rule("Library/Logs/\(id)", "Журналы", id, "doc.text.fill"),
                Rule("Library/Saved Application State/\(id).savedState", "Состояние окон", id, "macwindow", .data),
                Rule("Library/Application Scripts/\(id)", "Сценарии", id, "terminal.fill", .data)
            ]
            for name in [app.name, app.bundleName].compactMap({ $0 }) {
                guard name.count > 2, !name.hasPrefix("."), !name.contains("/"),
                      name.rangeOfCharacter(from: .controlCharacters) == nil,
                      !name.lowercased().hasPrefix("com.apple"),
                      !["apple", "devharbor"].contains(name.lowercased()) else { continue }
                for area in ["Application Support", "Caches", "Logs"] {
                    rules.append(Rule("Library/\(area)/\(name)", area, "Проверьте владельца папки",
                                      "folder.badge.questionmark", .possible))
                }
            }
            result = try collect(rules, includeEmpty: true)
        }
        result.items.insert(bundle, at: 0)
        return result
    }
}
