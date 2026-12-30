import Foundation

/// Browser profiles can contain sign-in data, sessions and local storage beside the cache.
/// Only regenerable subdirectories qualify for cache presets.
enum CachePolicy {
    private static let browserCaches = ["Cache", "Code Cache", "GPUCache", "DawnGraphiteCache", "DawnWebGPUCache"]
    static func webCaches(in root: URL) -> [URL] {
        var caches = [root.appending(path: "WebKit/NetworkCache")]
        var profiles = ["Browser", "config/htmlcache/Default", "Default", "User Data/Default"]
        for base in ["", "User Data", "Default/Partitions"] {
            let folder = base.isEmpty ? root : root.appending(path: base)
            guard isDirectory(folder), let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { continue }
            for name in names where !name.hasPrefix(".") {
                if base == "Default/Partitions" || name.range(of: #"^Profile [0-9]+\z"#, options: .regularExpression) != nil {
                    profiles.append(base.isEmpty ? name : base + "/" + name)
                }
            }
        }
        for profile in profiles {
            let folder = root.appending(path: profile)
            guard isDirectory(folder), isDirectory(folder.appending(path: "Cache/Cache_Data")) else { continue }
            caches += browserCaches.map { folder.appending(component: $0) }
        }
        return caches.filter(isDirectory)
    }

    struct Assessment {
        var blockedReason: String?
        var recognized = false
    }

    static let updateBlock = "Обновление"
    static let profileBlock = "Профиль"

    static func protection(_ root: URL) -> String? {
        assess(root).blockedReason
    }

    /// The uninstall preset may include a whole directory only after checking
    /// its contents. Smart Cleanup still offers individual web caches.
    static func assess(_ root: URL, uninstallScan: Scan? = nil, orphanedShipIt: Bool = false) -> Assessment {
        let name = root.lastPathComponent.lowercased()
        if name.hasSuffix(".shipit") && !orphanedShipIt { return Assessment(blockedReason: updateBlock) }
        if name == "ms-playwright" { return Assessment(blockedReason: "Браузеры") }
        if ["passkit", "geoservices", "gamekit", "familycircled"].contains(name) {
            return Assessment(blockedReason: "Система")
        }
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: root.path) else {
            return Assessment(blockedReason: "Нет доступа")
        }
        let names = Set(files.map { $0.lowercased() })
        if !orphanedShipIt && !names.isDisjoint(with: ["org.sparkle-project.sparkle", "updates"]) {
            return Assessment(blockedReason: updateBlock)
        }
        if names.contains("clipboard") { return Assessment(blockedReason: "Буфер обмена") }
        if let scan = uninstallScan, scan.isDirectory, scan.skipped == 0, !scan.containsSpecialEntries {
            if scan.directoriesOnly { return Assessment() }
            if containsOnlyCaches(root, files: files) { return Assessment(recognized: true) }
        }
        if ["com.spotify.client", "steam", "codex", "dia", "chrome"].contains(name) ||
            names.contains(where: { $0.hasPrefix("profile ") }) ||
            !names.isDisjoint(with: ["cookies", "indexeddb", "local storage", "browser", "sessions", "webkit",
                                    "user data", "default", "local state", "session storage"]) ||
            isDirectory(root.appending(path: "config/htmlcache")) { return Assessment(blockedReason: profileBlock) }
        return Assessment()
    }

    // Spotify keeps its media cache alongside sign-in data. Never infer that
    // an arbitrary directory called Data is disposable from its name alone.
    static func spotifyMediaCache(in root: URL) throws -> URL? {
        guard root.lastPathComponent == "com.spotify.client" else { return nil }
        let data = root.appending(component: "Data")
        let manager = FileManager.default
        guard isDirectory(data), let buckets = try? manager.contentsOfDirectory(atPath: data.path) else { return nil }
        var found = false
        for bucket in buckets {
            try Task.checkCancellation()
            let folder = data.appending(component: bucket)
            guard bucket.utf8.count == 2, bucket.utf8.allSatisfy(isHexDigit), isDirectory(folder),
                  let names = try? manager.contentsOfDirectory(atPath: folder.path) else { return nil }
            for name in names {
                var info = stat()
                guard name.hasPrefix(bucket), name.hasSuffix(".file"), name.utf8.count == 45,
                      name.utf8.prefix(40).allSatisfy(isHexDigit),
                      lstat(folder.appending(component: name).path, &info) == 0,
                      info.st_mode & S_IFMT == S_IFREG else { return nil }
                found = true
            }
        }
        return found ? data : nil
    }

    private static func isHexDigit(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (97...102).contains(byte)
    }

    // Only descend into ancestors of known cache directories. Even a zero-byte
    // file beside them can be profile data. Empty sibling directories are harmless.
    private static func containsOnlyCaches(_ root: URL, files: [String]) -> Bool {
        let caches = Set(webCaches(in: root).map(\.path))
        let network = files.contains("Cache.db")
        guard network || !caches.isEmpty else { return false }
        var pending = [(root, files)]
        while let (folder, names) = pending.popLast() {
            for name in names {
                let entry = folder.appending(component: name)
                if folder == root {
                    if network && (networkFiles.contains(name) || name == "async.log") {
                        var info = stat()
                        guard lstat(entry.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return false }
                        continue
                    }
                    if network && name == "fsCachedData" && isDirectory(entry) { continue }
                }
                guard isDirectory(entry) else { return false }
                if caches.contains(entry.path) { continue }
                guard let children = try? FileManager.default.contentsOfDirectory(atPath: entry.path) else { return false }
                if children.isEmpty { continue }
                guard caches.contains(where: { $0.hasPrefix(entry.path + "/") }) else { return false }
                pending.append((entry, children))
            }
        }
        return true
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR &&
            url.resolvingSymlinksInPath().path == url.path
    }

    private static let networkFiles: Set<String> = ["Cache.db", "Cache.db-wal", "Cache.db-shm"]

    static func application(_ root: URL) -> Risk {
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return .review }
        let names = Set(files)
        var db = stat()
        let networkOnly = names.contains("Cache.db") &&
            names.isSubset(of: networkFiles.union(["fsCachedData"])) &&
            lstat(root.appending(component: "Cache.db").path, &db) == 0 && db.st_mode & S_IFMT == S_IFREG
        return networkOnly ? .cache : .review
    }

    private static let products = ["Build", "Index.noindex"]

    private static func generatedProject(_ url: URL) -> Bool {
        url.lastPathComponent.range(of: #"-[a-z]{28}\z"#, options: .regularExpression) != nil
    }

    static func isProduct(_ url: URL) -> Bool {
        products.contains(url.lastPathComponent) && generatedProject(url.deletingLastPathComponent())
    }

    static func isDerived(_ url: URL, home: URL) -> Bool {
        let parent = url.deletingLastPathComponent()
        let root = home.appending(path: "Library/Developer/Xcode/DerivedData").path
        return parent.path == root || (isProduct(url) && parent.deletingLastPathComponent().path == root)
    }

    /// Never offer a mixed project and its children together. Keep checkouts and unknown siblings intact.
    static func splitProducts(in root: URL) -> [URL] {
        guard generatedProject(root), isDirectory(root), derivedData(root) == .review else { return [] }
        return products.map { root.appending(component: $0) }.filter(isDirectory)
    }

    static func derivedData(_ root: URL) -> Risk {
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: root.path),
              !files.contains(where: { $0.lowercased() == "sourcepackages" }) else { return .review }
        let name = root.lastPathComponent
        if isProduct(root) || ["ModuleCache.noindex", "SDKStatCaches.noindex", "CompilationCache.noindex"].contains(name) {
            return .cache
        }
        let generated = generatedProject(root) &&
            Set(files).isSubset(of: ["Build", "Index.noindex", "Logs", "ModuleCache.noindex", "info.plist"]) &&
            products.contains(where: { isDirectory(root.appending(component: $0)) })
        return generated ? .cache : .review
    }
}
