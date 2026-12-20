import Foundation

package enum JunkKind: String, CaseIterable, Sendable {
    case temporary = "Временные файлы"
    case logs = "Старые журналы"
    case reports = "Отчёты о сбоях"
    case partial = "Прерванные загрузки"
    case downloads = "Установщики и архивы"
    case caches = "Кэши приложений"
    case derived = "Сборки Xcode"
    case projects = "Зависимости и сборки проектов"

    package var days: Int {
        switch self {
        case .temporary: 7
        case .partial, .logs: 14
        case .downloads: 90
        default: 30
        }
    }

    var symbol: String {
        switch self {
        case .temporary: "clock.fill"
        case .logs, .reports: "doc.text.fill"
        case .partial, .downloads: "arrow.down.circle.fill"
        case .caches: "internaldrive.fill"
        case .derived, .projects: "hammer.fill"
        }
    }

    var folder: Bool { self == .caches || self == .derived || self == .projects }
    var risk: Risk { [.temporary, .logs, .reports].contains(self) ? .disposable : .review }
}

package struct JunkFinder: Sendable {
    private let home: URL
    private let temporary: [URL]
    private let trash: any Recycling

    package init(home: URL = .homeDirectory,
                 temporary: [URL] = [FileManager.default.temporaryDirectory, URL(filePath: "/tmp")],
                 trash: any Recycling = Trash()) {
        self.home = home
        self.temporary = temporary
        self.trash = trash
    }

    package func find(downloads: Bool, project: URL?, now: Date = Date()) throws -> Findings {
        let open = try OpenFiles()
        var result = Findings()
        var seen = Set<Identity>()
        let logs = home.appending(path: "Library/Logs")
        let downloadRoot = home.appending(path: "Downloads")
        let caches = home.appending(path: "Library/Caches")
        let builds = home.appending(path: "Library/Developer/Xcode/DerivedData")

        func visit(_ folder: URL, depth: Int, kind: (URL, Bool) -> JunkKind?) throws {
            try Task.checkCancellation()
            var directory = stat()
            guard lstat(folder.path, &directory) == 0 else {
                if errno != ENOENT { result.notes.append("Нет доступа к \(folder.path)") }
                return
            }
            guard directory.st_mode & S_IFMT == S_IFDIR || temporary.contains(folder),
                  folder.resolvingSymlinksInPath().path == folder.path,
                  let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else {
                result.notes.append("Пропущен недоступный каталог или ссылка • \(folder.path)")
                return
            }
            for name in names {
                try Task.checkCancellation()
                if name.hasPrefix(".") && name != ".build" { continue }
                let url = folder.appending(component: name, directoryHint: .inferFromPath)
                var info = stat()
                guard lstat(url.path, &info) == 0, info.st_uid == getuid() else { continue }
                let isFolder = info.st_mode & S_IFMT == S_IFDIR
                guard isFolder || info.st_mode & S_IFMT == S_IFREG else { continue }
                if let group = kind(url, isFolder) {
                    if let item = try candidate(url: url, kind: group, now: now, open: open),
                       case .trash(_, let id) = item.operation, seen.insert(id).inserted {
                        result.items.append(item)
                    }
                } else if depth > 1, isFolder, !name.hasPrefix("."),
                          !["app", "bundle", "photoslibrary", "framework", "pkg"].contains(url.pathExtension.lowercased()),
                          !["node_modules", "build", "target", "Library", "Pods", "vendor"].contains(name) {
                    try visit(url, depth: depth - 1, kind: kind)
                }
            }
        }

        for temp in temporary {
            try visit(temp, depth: 1) { url, directory in
                !directory && Self.tempName(url) ? .temporary : nil
            }
        }
        try visit(logs, depth: 3) { url, folder in
            guard !folder else { return nil }
            if ["ips", "crash", "spin", "hang", "diag"].contains(url.pathExtension.lowercased()) { return .reports }
            let name = url.lastPathComponent.lowercased()
            return name.range(of: #"\.log(?:\.\d+)?(?:\.gz)?$"#, options: .regularExpression) == nil ? nil : .logs
        }
        if downloads {
            try visit(downloadRoot, depth: 2) { url, directory in
                guard !directory else { return nil }
                let ext = url.pathExtension.lowercased()
                if ["part", "crdownload", "partial", "tmp"].contains(ext) { return .partial }
                return ["dmg", "pkg", "iso", "zip", "7z", "tar", "gz", "xz", "bz2"].contains(ext) ? .downloads : nil
            }
        }
        try visit(caches, depth: 1) { url, directory in
            let name = url.lastPathComponent.lowercased()
            guard directory, !name.hasPrefix("com.apple."), !Inventory.knownCache(url, home: home),
                  !["cloudkit", "google", "devharbor"].contains(name) else { return nil }
            return .caches
        }
        try visit(builds, depth: 1) { _, directory in directory ? .derived : nil }
        if let project {
            try visit(project, depth: 6) { url, directory in
                directory && Self.isProjectOutput(url) ? .projects : nil
            }
        }

        // A selected project may itself live under a cache or Downloads.
        let paths = Set(result.items.map(\.id))
        result.items.removeAll { item in
            guard var ancestor = item.url?.deletingLastPathComponent() else { return true }
            while ancestor.path != "/" {
                if paths.contains(ancestor.path) { return true }
                ancestor.deleteLastPathComponent()
            }
            return false
        }
        result.items.sort { ($0.bytes ?? 0) > ($1.bytes ?? 0) }
        return result
    }

    private static func tempName(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        return ["tmp", "temp"].contains(url.pathExtension.lowercased()) || name.hasPrefix("tmp.")
    }

    private static func isProjectOutput(_ url: URL, movedTo: URL? = nil) -> Bool {
        let manifests: [String]
        let markers: [String]
        switch url.lastPathComponent {
        case "node_modules":
            manifests = ["package.json"]
            markers = [".package-lock.json", ".yarn-integrity", ".yarn-state.yml", ".modules.yaml", ".pnpm"]
        case ".build":
            manifests = ["Package.swift"]
            markers = ["build.db", "debug.yaml", "release.yaml"]
        case "target":
            manifests = ["Cargo.toml", "pom.xml"]
            markers = [".rustc_info.json", "maven-status", "maven-archiver"]
        case "build":
            manifests = ["build.gradle", "build.gradle.kts", "pubspec.yaml", "CMakeLists.txt"]
            markers = ["CMakeCache.txt", "intermediates", "flutter_assets", "kotlin", "tmp/compileJava"]
        default: return false
        }
        guard markers.contains(where: { name in
            var info = stat()
            let path = (movedTo ?? url).appending(path: name)
            return lstat(path.path, &info) == 0 && [S_IFDIR, S_IFREG].contains(info.st_mode & S_IFMT)
        }) else { return false }
        return manifests.contains(where: { name in
            var info = stat()
            let file = url.deletingLastPathComponent().appending(component: name)
            return lstat(file.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
        }) && ProjectSafety.excludesTrackedFiles(url)
    }

    static func canRestore(_ url: URL, from source: URL, home: URL) -> Bool {
        let parent = url.deletingLastPathComponent().path
        if ["/tmp", FileManager.default.temporaryDirectory.path].contains(parent) { return tempName(url) }
        let downloads = home.appending(path: "Downloads").path
        if url.path.hasPrefix(downloads + "/") { return true }
        return isProjectOutput(url, movedTo: source)
    }

    func revalidate(_ item: Candidate, now: Date = Date(), open: OpenFiles? = nil) throws {
        guard let kind = item.junk, let url = item.url,
              kind != .projects || Self.isProjectOutput(url),
              let current = try candidate(url: url, kind: kind, now: now, open: open ?? OpenFiles()),
              item.operation == current.operation, item.bytes == current.bytes, item.activity == current.activity else {
            throw HarborError("Объект изменился или используется. Обновите результаты.")
        }
    }

    private func candidate(url: URL, kind: JunkKind, now: Date, open: OpenFiles) throws -> Candidate? {
        var info = stat()
        let cutoff = Int(now.timeIntervalSince1970) - kind.days * 86_400
        guard lstat(url.path, &info) == 0, info.st_uid == getuid(),
              info.st_mtimespec.tv_sec <= cutoff, !open.contains(info), let id = try? trash.identity(url) else { return nil }
        let bytes: Int64
        var modified = info.st_mtimespec.tv_sec
        if kind.folder {
            guard info.st_mode & S_IFMT == S_IFDIR,
                  let scan = try? DiskScanner(checking: open).size(url), scan.skipped == 0,
                  !scan.hasOpenFiles, !scan.mixedOwnership,
                  !scan.containsRepository, scan.newestModification <= cutoff else { return nil }
            bytes = scan.bytes
            modified = scan.newestModification
        } else {
            guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { return nil }
            bytes = info.st_blocks * 512
        }
        guard bytes > 0 else { return nil }
        return Candidate(title: url.lastPathComponent, subtitle: (url.path as NSString).abbreviatingWithTildeInPath,
                         icon: kind.symbol, bytes: bytes, risk: kind.risk, operation: .trash(url, id), junk: kind,
                         activity: .modified(modified))
    }
}
