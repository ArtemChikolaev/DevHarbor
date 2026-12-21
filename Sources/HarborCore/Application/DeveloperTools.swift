import Foundation

/// Allowlist for the Tools page and for restoring its entries from the Trash.
/// In particular, never turn a version manager, SDK, or the complete Pub cache into a target.
enum DeveloperTools {
    static let cpp = "Library/Caches/vscode-cpptools"
    static let flutter = "development/flutter"
    static let versions = "fvm/versions"
    static let artifacts = "/bin/cache/artifacts"
    static let wrappers = ".gradle/wrapper/dists"
    static let wrapperGroup = "JVM и Android"
    static let indexes = "Индексы"
    static let dart = "Flutter и Dart"
    static let fixed: [Inventory.Rule] = [
        .init(".dartServer/.analysis-driver", "Dart Analysis Server", "IDE заново построит индексы при открытии проекта.",
              "text.magnifyingglass", group: indexes),
        .init(".pub-cache/hosted/pub.dev", "Pub · пакеты pub.dev",
              "Проверьте локальные правки. Понадобятся сеть и pub get. Глобальные команды могут потребовать повторной активации.",
              "shippingbox.fill", .review, group: dart),
        .init("go/pkg/mod", "Go · кэш модулей",
              "Для повторной загрузки исходников нужен доступ к репозиториям. Проверьте локальные правки.",
              "shippingbox.fill", .review, group: "Go"),
        .init("Library/Caches/go-build", "Go · результаты сборки", "Go пересоберёт пакеты.",
              "hammer.fill", group: "Go")
    ]

    static func known(_ url: URL, home: URL) -> Bool {
        guard url.path.hasPrefix(home.path + "/") else { return false }
        let path = String(url.path.dropFirst(home.path.count + 1))
        return fixed.contains { $0.path == path } || path == flutter + artifacts ||
            path.range(of: #"^fvm/versions/[0-9]+\.[0-9]+\.[0-9]+/bin/cache/artifacts\z"#, options: .regularExpression) != nil ||
            path.range(of: #"^Library/Caches/vscode-cpptools/[0-9a-f]{32}\z"#, options: .regularExpression) != nil
    }

    private static func children(_ path: String, home: URL) -> [String] {
        let root = home.appending(path: path)
        guard (try? Trash().identity(root)) != nil else { return [] }
        return (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
    }

    static func rules(home: URL) -> [Inventory.Rule] {
        var rules = fixed
        func addFlutter(_ root: String, title: String) {
            let path = root + artifacts
            guard known(home.appending(path: path), home: home),
                  (try? Trash().identity(home.appending(path: root + "/bin/flutter"))) != nil else { return }
            rules.append(.init(path, title, "Сохраняет SDK. Для загрузки артефактов потребуется flutter precache и сеть.",
                               "hammer.fill", group: dart))
        }
        addFlutter(flutter, title: "Flutter · артефакты движка")
        for version in children(versions, home: home) {
            addFlutter(versions + "/" + version, title: "FVM · Flutter " + version + " · артефакты")
        }
        for name in children(wrappers, home: home) where name.hasPrefix("gradle-") {
            rules.append(.init(wrappers + "/" + name, name, "Gradle Wrapper повторно загрузит эту версию при сборке.",
                               "shippingbox.fill", .review, group: wrapperGroup))
        }
        for name in children(cpp, home: home) {
            let path = cpp + "/" + name
            guard known(home.appending(path: path), home: home) else { continue }
            rules.append(.init(path, "VS Code · C++ · " + name.prefix(8),
                               "Расширение C/C++ заново проиндексирует проект.", "chevron.left.forwardslash.chevron.right",
                               group: "VS Code · индексы C++"))
        }
        return rules
    }

    static func blocked(_ url: URL, home: URL, open: OpenFiles) -> String? {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return "Не папка" }
        if url.deletingLastPathComponent().path == home.appending(path: cpp).path {
            let allowed = [".browse.VC.db", ".browse.VC.db-shm", ".browse.VC.db-wal", ".browse.VC.db.lock"]
            guard let files = try? FileManager.default.contentsOfDirectory(atPath: url.path),
                  files.contains(".browse.VC.db"), Set(files).isSubset(of: allowed),
                  files.allSatisfy({ lstat(url.appending(component: $0).path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG })
            else { return "Другие данные" }
        }
        if url.path.hasSuffix(artifacts) {
            let bin = url.deletingLastPathComponent().deletingLastPathComponent()
            let launcher = bin.appending(component: "flutter")
            guard (try? Trash().identity(launcher)) != nil, lstat(launcher.path, &info) == 0,
                  info.st_mode & S_IFMT == S_IFREG else { return "SDK изменился" }
            let lock = bin.appending(path: "cache/lockfile")
            if lstat(lock.path, &info) == 0 && open.contains(info) { return "Идёт сборка" }
        }
        return nil
    }
}
