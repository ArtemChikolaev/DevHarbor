import Foundation
import CoreServices

/// A restore is limited to one explicitly recorded uninstall, never a time-based group.
package struct ApplicationRestore: Identifiable, Sendable {
    package let id: UUID
    package let bundle: URL
    package let records: [Receipt]
    package var pending: [Receipt] { records.filter { !$0.restored } }
    private let trash: Trash
    private let home: URL

    package init?(_ operation: HistoryOperation, home: URL = .homeDirectory) {
        let items = operation.records
        let apps = items.filter { record in
            guard let url = record.original, url.pathExtension.lowercased() == "app" else { return false }
            return url.path.hasPrefix("/Applications/") || url.path.hasPrefix(home.appending(path: "Applications").path + "/")
        }
        guard !operation.estimated, apps.count == 1, let app = apps.first, let url = app.original,
              items.allSatisfy({ $0.batchID == operation.id && $0.trashed != nil && $0.identity != nil }),
              Set(items.compactMap { $0.original?.path }).count == items.count,
              Set(items.map(\.id)).count == items.count else { return nil }
        id = operation.id
        bundle = url
        trash = Trash(home: home)
        self.home = home
        let others = items.filter { $0.id != app.id }
        records = [app] + others.filter { !$0.isLaunchItem } + others.filter(\.isLaunchItem)
    }

    /// Check all paths before the first move. Repeat each check just before the move.
    func validate(_ record: Receipt) throws -> (source: URL, target: URL, finder: Bool) {
        let system = record.original?.path.hasPrefix("/Library/") == true
        let (source, target) = try trash.restorePaths(record, systemService: system)
        let folder = target.deletingLastPathComponent().path
        if record.isLaunchItem && !Installation.linked(source, toBundle: bundle) &&
            !(records[0].bundleID.map {
                Installation.supportAgent(source, original: target, bundle: bundle, id: $0, home: home)
            } ?? false) {
            throw HarborError("Не удалось подтвердить связь службы с приложением.")
        }
        if system {
            var owner = stat()
            let package = records[0].restored || records[0].isBackInPlace ? bundle : records[0].trashed
            guard let package, lstat(package.path, &owner) == 0,
                  owner.st_uid == 0, owner.st_mode & S_IFMT == S_IFDIR, owner.st_mode & 0o022 == 0,
                  record.isLaunchItem, ["/Library/LaunchDaemons", "/Library/LaunchAgents"].contains(folder),
                  bundle.path.hasPrefix("/Applications/") else {
                throw HarborError("Недопустимый путь к службе.")
            }
        }
        var info = stat()
        guard lstat(source.path, &info) == 0 else { throw HarborError("Объект исчез из Корзины.") }
        if system || info.st_uid != getuid() {
            guard info.st_uid == 0, system || target.path == bundle.path,
                  source.lastPathComponent == target.lastPathComponent,
                  !system || (info.st_mode & 0o022 == 0 && info.st_nlink == 1) else {
                throw HarborError("Проверьте имя и права объекта в Finder.")
            }
            return (source, target, true)
        }
        return (source, target, false)
    }

    func preflight() throws {
        for record in records {
            do {
                if record.restored {
                    guard record.isBackInPlace else { throw HarborError("Ранее возвращённый объект изменился.") }
                } else {
                    _ = try validate(record)
                }
            } catch { throw HarborError("\(record.title) • \(error.localizedDescription)") }
        }
    }

    package func perform(journal: Journal) throws {
        var history = try journal.loadForRestore()
        let indices = history.indices.filter { history[$0].batchID == id }
        let preview = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        guard indices.count == records.count, Set(indices.map { history[$0].id }) == Set(preview.keys),
              indices.allSatisfy({ preview[history[$0].id] == history[$0] }) else {
            throw HarborError("Состав операции изменился. Обновите историю.")
        }
        try preflight()
        try journal.prepare()
        // loadForRestore reconciles completed moves even after interruption.
        for record in pending {
            let (source, target, finder) = try validate(record)
            if record.isLaunchItem {
                guard records[0].isBackInPlace else {
                    throw HarborError("Невозможно подтвердить приложение для службы.")
                }
            }
            if finder {
                try FinderTrash.restore(source, to: target)
            } else {
                // validate() checked both paths and, for launch items, the owning application.
                try FileManager.default.moveItem(at: source, to: target)
            }
            guard record.isBackInPlace, let index = indices.first(where: { history[$0].id == record.id }) else {
                throw HarborError("Проверьте возвращённый объект в Finder.")
            }
            history[index].restored = true
        }
        try journal.save(history)
        if pending.contains(where: { $0.original?.path == bundle.path }) {
            records[0].registerRestoredApplication()
        }
    }
}

package extension Receipt {
    var restoredApplicationURL: URL? {
        guard let original, let bundleID, isBackInPlace,
              (try? Inventory().application(at: original))?.bundleID == bundleID else { return nil }
        return original
    }

    // Registration and Spotlight import are independent of the filesystem move.
    // Request just this bundle, without launching it or rebuilding the system index.
    func registerRestoredApplication() {
        guard let original = restoredApplicationURL else { return }
        LSRegisterURL(original as CFURL, true)
        requestSpotlightImport()
    }

    @discardableResult
    func requestSpotlightImport() -> Bool {
        guard let original = restoredApplicationURL else { return false }
        let task = Process()
        task.executableURL = URL(filePath: "/usr/bin/mdimport")
        task.arguments = ["-i", original.path]
        return (try? LocalCommands.output(task, timeout: .seconds(3))) != nil
    }

    enum SearchStatus: Sendable { case missing, pending, indexed, unavailable }

    // Reading metadata by URL does not establish that the restored copy is
    // returned by a Spotlight search. Query the parent directory and match its path.
    func spotlightStatus() -> SearchStatus {
        guard let original = restoredApplicationURL, let bundleID else { return .missing }
        // Inventory validates the on-disk bundle identifier before use here.
        let predicate = "kMDItemCFBundleIdentifier == \"\(bundleID)\""
        guard let query = MDQueryCreate(nil, predicate as CFString, nil, nil) else { return .unavailable }
        MDQuerySetSearchScope(query, [original.deletingLastPathComponent().path] as CFArray, 0)
        guard MDQueryExecute(query, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { return .unavailable }
        for index in 0..<MDQueryGetResultCount(query) {
            guard let raw = MDQueryGetResultAtIndex(query, index) else { continue }
            let item = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
            if MDItemCopyAttribute(item, kMDItemPath) as? String == original.path { return .indexed }
        }
        return .pending
    }

    var isBackInPlace: Bool {
        guard let original, let identity else { return false }
        return (try? Trash().identity(original)) == identity
    }

    var isLaunchItem: Bool {
        guard let url = original, url.pathExtension.lowercased() == "plist" else { return false }
        return ["launchdaemons", "launchagents"].contains(url.deletingLastPathComponent().lastPathComponent.lowercased())
    }
}

package extension Journal {
    func loadForRestore() throws -> [Receipt] {
        var records = try load()
        for index in records.indices where !records[index].restored && records[index].batchID != nil {
            try Task.checkCancellation()
            if records[index].isBackInPlace { records[index].restored = true }
        }
        return records
    }
}
