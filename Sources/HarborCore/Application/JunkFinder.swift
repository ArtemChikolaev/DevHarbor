import Foundation

package enum JunkKind: String, CaseIterable, Sendable {
    case temporary = "Временные файлы"
    case logs = "Журналы приложений"
    case reports = "Отчёты о сбоях"
    case partial = "Прерванные загрузки"
    case downloads = "Установщики и архивы"
    case caches = "Кэши приложений"
    case packages = "Кэши пакетных менеджеров"
    case derived = "Сборки Xcode"
    case projects = "Зависимости и сборки проектов"

    package var days: Int {
        switch self {
        case .partial: 14
        case .temporary, .caches, .packages, .derived, .logs: 0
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
        case .packages: "shippingbox.fill"
        case .derived, .projects: "hammer.fill"
        }
    }

    var folder: Bool { [.caches, .packages, .derived, .projects].contains(self) }

    package var detail: String {
        switch self {
        case .temporary: "До 7 дней — только ручной выбор"
        case .caches: "Любой срок • закройте приложения перед очисткой"
        case .packages: "Пакеты придётся скачать заново"
        case .derived: "Кэши и файлы сборки любого возраста"
        case .logs: "Автовыбор от 14 дней"
        default: "От \(days) дн."
        }
    }

    func risk(at url: URL, modified: Int, now: Date) -> Risk {
        let age = Int(now.timeIntervalSince1970) - modified
        guard modified > 0, age >= 0 else { return .review }
        switch self {
        case .reports: return .disposable
        case .temporary where age >= 7 * 86_400: return .disposable
        case .logs where age >= 14 * 86_400: return .disposable
        case .caches: return CachePolicy.application(url)
        case .derived: return CachePolicy.derivedData(url)
        default: return .review
        }
    }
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

    package func find(downloads: Bool, project: URL?, projectsOnly: Bool = false, now: Date = Date()) throws -> Findings {
        try find(downloads: downloads, projects: project.map { [$0] } ?? [], projectsOnly: projectsOnly, now: now)
    }

    package func find(downloads: Bool, projects: [URL], projectsOnly: Bool = false, now: Date = Date()) throws -> Findings {
        let open = try OpenFiles()
        var result = Findings()
        // This sparse disk contains volumes and images. It must never become a cleanup candidate.
        let disk = home.appending(path: "Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw")
        var diskInfo = stat()
        if lstat(disk.path, &diskInfo) == 0, diskInfo.st_mode & S_IFMT == S_IFREG,
           diskInfo.st_uid == getuid(), (try? trash.identity(disk)) != nil {
            result.dockerDiskBytes = diskInfo.st_blocks * 512
        }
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
                    if group == .derived {
                        let products = CachePolicy.splitProducts(in: url)
                        if !products.isEmpty {
                            for part in products {
                                guard let product = try candidate(url: part, kind: .derived, now: now, open: open),
                                      case .trash(_, let id) = product.operation, seen.insert(id).inserted else { continue }
                                result.items.append(product)
                            }
                            continue
                        }
                    }
                    guard var item = try candidate(url: url, kind: group, now: now, open: open),
                          case .trash(_, let id) = item.operation, seen.insert(id).inserted else { continue }
                    if group == .caches {
                        let parts = CachePolicy.webCaches(in: url)
                        if !parts.isEmpty {
                            for part in parts {
                                try Task.checkCancellation()
                                guard var cache = try candidate(url: part, kind: .caches, now: now, open: open, webRoot: url),
                                      case .trash(_, let partID) = cache.operation, seen.insert(partID).inserted else { continue }
                                cache.blockedReason = item.blockedReason ?? cache.blockedReason
                                result.items.append(cache)
                            }
                            continue
                        }
                        item.blockedReason = CachePolicy.protection(url) ?? item.blockedReason
                    }
                    result.items.append(item)
                } else if depth > 1, isFolder, !name.hasPrefix("."),
                          !["app", "bundle", "photoslibrary", "framework", "pkg"].contains(url.pathExtension.lowercased()),
                          !["node_modules", "build", "target", "Library", "Pods", "vendor"].contains(name) {
                    try visit(url, depth: depth - 1, kind: kind)
                }
            }
        }

        if !projectsOnly {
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
                      !["cloudkit", "google", "devharbor", "vscode-cpptools"].contains(name) else { return nil }
                return .caches
            }
            // Chrome shares its vendor directory with IDE caches. Never offer the parent.
            let chrome = caches.appending(path: "Google/Chrome")
            if (try? trash.identity(chrome)) != nil {
                try visit(chrome.deletingLastPathComponent(), depth: 1) { url, directory in
                    directory && url.path == chrome.path ? .caches : nil
                }
            }
            for cache in Inventory.packageCaches {
                try Task.checkCancellation()
                let url = home.appending(path: cache.path)
                if let item = try candidate(url: url, kind: .packages, now: now, open: open, packageCache: cache),
                   case .trash(_, let id) = item.operation, seen.insert(id).inserted {
                    result.items.append(item)
                }
            }
            try visit(builds, depth: 1) { _, directory in directory ? .derived : nil }
        } else { result.dockerDiskBytes = nil }
        for project in projects {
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
        let files = try open ?? OpenFiles()
        let changed = HarborError("Объект изменился или используется. Обновите результаты.")
        guard let kind = item.junk, let url = item.url else { throw changed }
        if let root = item.webCacheRoot {
            // A sibling cache may already have been moved in this batch. Recheck the
            // profile for open files, not for the presence of that sibling.
            guard let profile = try candidate(url: root, kind: .caches, now: now, open: files),
                  profile.blockedReason == nil else { throw changed }
        } else if kind == .caches {
            guard CachePolicy.protection(url) == nil, CachePolicy.webCaches(in: url).isEmpty else { throw changed }
        }
        let cache = kind == .packages ? Inventory.packageCaches.first { home.appending(path: $0.path).path == url.path } : nil
        guard kind != .projects || Self.isProjectOutput(url),
              kind != .derived || (CachePolicy.isDerived(url, home: home) && CachePolicy.splitProducts(in: url).isEmpty),
              let current = try candidate(url: url, kind: kind, now: now, open: files,
                                          webRoot: item.webCacheRoot, packageCache: cache),
              current.blockedReason == nil, !item.safeForJunkSelection || current.safeForJunkSelection,
              item.operation == current.operation, item.revision == current.revision,
              item.bytes == current.bytes, item.activity == current.activity else {
            throw changed
        }
    }

    private func candidate(url: URL, kind: JunkKind, now: Date, open: OpenFiles,
                           webRoot: URL? = nil, packageCache: (path: String, title: String, risk: Risk)? = nil) throws -> Candidate? {
        var info = stat()
        let cutoff = kind.days == 0 ? Int.max : Int(now.timeIntervalSince1970) - kind.days * 86_400
        guard lstat(url.path, &info) == 0, info.st_uid == getuid(),
              info.st_mtimespec.tv_sec <= cutoff, let id = try? trash.identity(url) else { return nil }
        let bytes: Int64
        var revision = TreeRevision()
        var modified = info.st_mtimespec.tv_sec
        var busy = open.contains(info)
        var block: String?
        if kind.folder {
            guard info.st_mode & S_IFMT == S_IFDIR,
                  let scan = try? DiskScanner(checking: open).size(url), scan.skipped == 0,
                  !scan.mixedOwnership, !scan.containsRepository, scan.newestModification <= cutoff else { return nil }
            block = scan.cleanupBlock
            busy = busy || scan.hasOpenFiles
            bytes = scan.bytes
            revision = scan.revision
            modified = scan.newestModification
        } else {
            guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { return nil }
            bytes = info.st_blocks * 512
            revision.include(info)
        }
        guard bytes > 0, !busy || (kind.days == 0 && kind != .temporary) else { return nil }
        let risk: Risk
        let title: String
        if let webRoot {
            guard url.path.hasPrefix(webRoot.path + "/") else { return nil }
            let profile = url.deletingLastPathComponent().lastPathComponent
            let prefix = ["Browser", "WebKit", "Default"].contains(profile) ? "" : profile + " · "
            title = webRoot.lastPathComponent + " · " + prefix + url.lastPathComponent
            risk = .cache
        } else {
            if kind == .derived && CachePolicy.isProduct(url) {
                title = url.deletingLastPathComponent().lastPathComponent + " · " + url.lastPathComponent
            } else {
                title = packageCache?.title ?? url.lastPathComponent
            }
            if kind == .packages && url.deletingLastPathComponent().path == home.appending(path: "Library/Caches").path {
                block = block ?? CachePolicy.protection(url)
            }
            risk = packageCache?.risk == .cache ? .cache : kind.risk(at: url, modified: modified, now: now)
        }
        let groups: Set<String> = (kind == .packages || kind == .derived) && url.path.hasPrefix(home.path + "/")
            ? Inventory.sharedCategories(String(url.path.dropFirst(home.path.count + 1))) : []
        return Candidate(title: title,
                         subtitle: (url.path as NSString).abbreviatingWithTildeInPath,
                         icon: kind.symbol, bytes: bytes, risk: risk,
                         operation: .trash(url, id), mergedCategories: groups, junk: kind, webCacheRoot: webRoot,
                         activity: .modified(modified), blockedReason: block ?? (busy ? "Используется" : nil),
                         revision: revision)
    }
}
