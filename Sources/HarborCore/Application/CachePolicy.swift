import Foundation

/// Browser profiles can contain sign-in data, sessions and local storage beside the cache.
/// Only offer their regenerable subdirectories, never the entire profile in the same scan.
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

    /// Keep a staged installer and updater state together. A running updater can
    /// be waiting for its host to quit even when the download itself is closed.
    static func protection(_ root: URL) -> String? {
        let name = root.lastPathComponent.lowercased()
        if name.hasSuffix(".shipit") { return "Обновление" }
        if name == "ms-playwright" { return "Браузеры" }
        if ["passkit", "geoservices", "gamekit", "familycircled"].contains(name) { return "Система" }
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return "Нет доступа" }
        let names = Set(files.map { $0.lowercased() })
        if !names.isDisjoint(with: ["org.sparkle-project.sparkle", "updates"]) { return "Обновление" }
        if names.contains("clipboard") { return "Буфер обмена" }
        if ["com.spotify.client", "steam", "codex", "dia", "chrome"].contains(name) ||
            names.contains(where: { $0.hasPrefix("profile ") }) ||
            !names.isDisjoint(with: ["cookies", "indexeddb", "local storage", "browser", "sessions", "webkit",
                                    "user data", "default", "local state", "session storage"]) ||
            isDirectory(root.appending(path: "config/htmlcache")) { return "Профиль" }
        return nil
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR &&
            url.resolvingSymlinksInPath().path == url.path
    }

    static func application(_ root: URL) -> Risk {
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return .review }
        let names = Set(files)
        var db = stat()
        let networkOnly = names.contains("Cache.db") &&
            names.isSubset(of: ["Cache.db", "Cache.db-wal", "Cache.db-shm", "fsCachedData"]) &&
            lstat(root.appending(component: "Cache.db").path, &db) == 0 && db.st_mode & S_IFMT == S_IFREG
        return networkOnly ? .cache : .review
    }

    static func derivedData(_ root: URL, old: Bool) -> Risk {
        let name = root.lastPathComponent
        if ["ModuleCache.noindex", "SDKStatCaches.noindex", "CompilationCache.noindex"].contains(name) {
            return .cache
        }
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: root.path),
              !files.contains("SourcePackages") else { return .review }
        let generated = name.range(of: #"-[a-z]{28}\z"#, options: .regularExpression) != nil &&
            Set(files).isSubset(of: ["Build", "Index.noindex", "Logs", "ModuleCache.noindex", "info.plist"]) &&
            files.contains(where: { $0 == "Build" || $0 == "Index.noindex" })
        return old || generated ? .cache : .review
    }
}
