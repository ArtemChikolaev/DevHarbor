import Foundation

/// Browser profiles can contain sign-in data, sessions and local storage beside the cache.
/// Only offer their regenerable subdirectories, never the entire profile in the same scan.
enum CachePolicy {
    private static let browserCaches = ["Cache", "Code Cache", "GPUCache", "DawnGraphiteCache", "DawnWebGPUCache"]
    private static let profiles = ["Browser", "config/htmlcache/Default"]

    static func webCaches(in root: URL) -> [URL] {
        var caches = [root.appending(path: "WebKit/NetworkCache")]
        for profile in profiles {
            let folder = root.appending(path: profile)
            guard isDirectory(folder), isDirectory(folder.appending(path: "Cache/Cache_Data")) else { continue }
            caches += browserCaches.map { folder.appending(component: $0) }
        }
        return caches.filter(isDirectory)
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR &&
            url.resolvingSymlinksInPath().path == url.path
    }

    static func application(_ root: URL, old: Bool) -> Risk {
        guard !["ms-playwright", "passkit", "com.spotify.client", "steam"].contains(root.lastPathComponent.lowercased()),
              let files = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return .review }
        let names = Set(files)
        let protectedNames = ["clipboard", "cookies", "indexeddb", "local storage", "browser", "sessions", "webkit"]
        guard Set(files.map { $0.lowercased() }).isDisjoint(with: protectedNames),
              !isDirectory(root.appending(path: "config/htmlcache")) else {
            return .review
        }
        var db = stat()
        let networkOnly = names.contains("Cache.db") &&
            names.isSubset(of: ["Cache.db", "Cache.db-wal", "Cache.db-shm", "fsCachedData"]) &&
            lstat(root.appending(component: "Cache.db").path, &db) == 0 && db.st_mode & S_IFMT == S_IFREG
        return old || networkOnly ? .cache : .review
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
