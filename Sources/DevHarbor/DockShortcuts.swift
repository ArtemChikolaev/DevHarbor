import AppKit
import HarborCore

/// Only remove file tiles for the exact bundle that was successfully moved.
/// Never write the whole domain or reconstruct tiles from a label or bundle ID.
enum DockShortcuts {
    private static let dock = "com.apple.dock"
    private static let keys = ["persistent-apps", "recent-apps", "persistent-others"]

    static func matches(_ tile: Any, app: Application, destination: URL) -> Bool {
        guard let entry = tile as? [String: Any], entry["tile-type"] as? String == "file-tile",
              let data = entry["tile-data"] as? [String: Any],
              let file = data["file-data"] as? [String: Any],
              let raw = file["_CFURLString"] as? String else { return false }
        if let id = data["bundle-identifier"] as? String, !id.isEmpty,
           id.caseInsensitiveCompare(app.bundleID) != .orderedSame { return false }
        let url: URL
        if raw.hasPrefix("/") {
            url = URL(filePath: raw)
        } else {
            guard let value = URL(string: raw), value.isFileURL,
                  ["", "localhost"].contains(value.host ?? ""), value.query == nil, value.fragment == nil else { return false }
            url = value
        }
        let path = comparisonPath(url.standardizedFileURL.path)
        return path == comparisonPath(app.url.path) || path == comparisonPath(destination.path)
    }

    static func update(after outcome: Outcome, app: Application, domain: String = dock) throws {
        var info = stat()
        guard outcome.completedIDs.contains(app.id),
              let receipt = outcome.receipts.first(where: { $0.original?.path == app.id && $0.bundleID == app.bundleID }),
              let destination = receipt.trashed, let expected = receipt.identity,
              (try? Trash().identity(destination)) == expected,
              lstat(app.id, &info) == -1, errno == ENOENT else { return }
        let error = HarborError("Приложение перемещено. Не удалось обновить Dock. Проверьте ярлык вручную.")
        let name = domain as CFString
        let user = kCFPreferencesCurrentUser
        let host = kCFPreferencesAnyHost
        func sync() throws {
            guard CFPreferencesSynchronize(name, user, host) else { throw error }
        }
        func list(_ key: String) -> [Any]? {
            CFPreferencesCopyValue(key as CFString, name, user, host) as? [Any]
        }
        func isTarget(_ tile: Any) -> Bool { matches(tile, app: app, destination: destination) }
        try sync()
        var updates: [String: [Any]] = [:]
        for key in keys {
            guard let tiles = list(key), tiles.contains(where: isTarget) else { continue }
            guard !CFPreferencesAppValueIsForced(key as CFString, name) else { throw error }
            updates[key] = tiles.filter { !isTarget($0) }
        }
        guard !updates.isEmpty else { return }
        try sync()
        for (key, remaining) in updates {
            guard let current = list(key),
                  (current.filter { !isTarget($0) } as NSArray).isEqual(to: remaining) else { throw error }
        }
        CFPreferencesSetMultiple(updates as CFDictionary, nil, name, user, host)
        try sync()
        for key in updates.keys {
            guard let current = list(key), !current.contains(where: isTarget) else { throw error }
        }
        guard domain == dock else { return }
        // Dock caches its tiles. Refresh only this user's Dock when a tile actually changed.
        for process in NSRunningApplication.runningApplications(withBundleIdentifier: dock)
            where process.bundleURL?.path == "/System/Library/CoreServices/Dock.app" && !process.isTerminated {
            let pid = process.processIdentifier
            guard pid > 1, kill(pid, SIGTERM) == 0 || errno == ESRCH else { throw error }
        }
    }
}
