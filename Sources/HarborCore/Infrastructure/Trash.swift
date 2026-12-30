import Foundation

/// Only explicit refusals are conclusive, and only while the original identity
/// is still at the source. A timeout or an unexpected Finder reply is not one.
package enum MoveRefusal: LocalizedError {
    case permission, cancelled, automation

    package static func classify(_ error: Error) -> Self? {
        if let refusal = error as? Self { return refusal }
        let failure = error as NSError
        switch failure.domain {
        case NSCocoaErrorDomain:
            if failure.code == NSUserCancelledError { return .cancelled }
            if [NSFileWriteNoPermissionError, NSFileReadNoPermissionError].contains(failure.code) { return .permission }
            if [NSFileWriteUnknownError, NSFileReadUnknownError].contains(failure.code),
               let cause = failure.userInfo[NSUnderlyingErrorKey] as? NSError,
               cause.domain == NSPOSIXErrorDomain || cause.domain == NSOSStatusErrorDomain {
                return classify(cause)
            }
        case NSPOSIXErrorDomain:
            if [Int(EPERM), Int(EACCES)].contains(failure.code) { return .permission }
        case NSOSStatusErrorDomain:
            if failure.code == -128 { return .cancelled }
            if [-54, -5000].contains(failure.code) { return .permission }
            if failure.code == -1743 { return .automation }
        default: break
        }
        return nil
    }

    package var errorDescription: String? {
        switch self {
        case .permission: "macOS не разрешила перенос. Проверьте права в Finder или снимите отметку с этого объекта."
        case .cancelled: "Перемещение отменено."
        case .automation: "Нет доступа к Finder. Разрешите DevHarbor управлять Finder в настройках «Конфиденциальность и безопасность» → «Автоматизация» и повторите попытку."
        }
    }
}

package struct Trash: Recycling {
    private let home: URL

    package init(home: URL = .homeDirectory) { self.home = home }

    package func identity(_ url: URL) throws -> Identity {
        var info = stat()
        guard url.isFileURL, url.standardizedFileURL.path == url.path,
              url.resolvingSymlinksInPath().path == url.path,
              lstat(url.path, &info) == 0,
              [S_IFDIR, S_IFREG].contains(info.st_mode & S_IFMT) else {
            throw HarborError("Недоступный путь или символическая ссылка. \(url.path)")
        }
        return Identity(device: info.st_dev, inode: info.st_ino,
                        created: info.st_birthtimespec.tv_sec, nanos: info.st_birthtimespec.tv_nsec)
    }

    package func move(_ source: URL, expected: Identity) throws -> URL {
        guard try identity(source) == expected else {
            throw HarborError("Объект изменился. Повторите сканирование.")
        }
        var result: NSURL?
        try FileManager.default.trashItem(at: source, resultingItemURL: &result)
        guard let result else { throw HarborError("Перемещено в Корзину. Для возврата используйте Finder.") }
        return result as URL
    }

    package func restore(_ receipt: Receipt) throws {
        guard !receipt.isLaunchItem else {
            throw HarborError("Используйте восстановление приложения для проверки файла автозапуска.")
        }
        let (source, target) = try restorePaths(receipt)
        try FileManager.default.moveItem(at: source, to: target)
    }

    func restorePaths(_ receipt: Receipt, systemService: Bool = false) throws -> (URL, URL) {
        guard !receipt.restored, let source = receipt.trashed, let target = receipt.original,
              target.isFileURL, target.path == target.standardizedFileURL.path,
              source.deletingLastPathComponent().path == home.appending(path: ".Trash").path,
              (systemService && receipt.isLaunchItem &&
               ["/Library/LaunchDaemons", "/Library/LaunchAgents"].contains(target.deletingLastPathComponent().path)) ||
              Inventory.knownCache(target, home: home) || JunkFinder.canRestore(target, from: source, home: home) ||
              [home.appending(path: "Library"), home.appending(path: "Applications"), URL(filePath: "/Applications")]
                .contains(where: { target.path.hasPrefix($0.path + "/") }),
              let expected = receipt.identity, try identity(source) == expected else {
            throw HarborError("Не удалось подтвердить путь или найти объект в Корзине. Проверьте его через Finder.")
        }
        let parent = target.deletingLastPathComponent()
        var info = stat()
        guard parent.resolvingSymlinksInPath().path == parent.path,
              lstat(parent.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              lstat(target.path, &info) == -1, errno == ENOENT else {
            throw HarborError("Исходный путь занят или изменился. Восстановите файл вручную через Finder.")
        }
        return (source, target)
    }
}

package extension Receipt {
    enum RestoreState: Sendable { case available, finder, missing }

    var restoreState: RestoreState {
        guard let trashed, let identity else { return .missing }
        if trashed.deletingLastPathComponent().path != URL.homeDirectory.appending(path: ".Trash").path { return .finder }
        var info = stat()
        guard lstat(trashed.path, &info) == 0 else { return errno == ENOENT ? .missing : .finder }
        guard info.st_dev == identity.device, info.st_ino == identity.inode,
              info.st_birthtimespec.tv_sec == identity.created, info.st_birthtimespec.tv_nsec == identity.nanos
        else { return .missing }
        return info.st_uid == getuid() && !requiresFinder ? .available : .finder
    }

    var requiresFinder: Bool {
        guard let trashed else { return false }
        return original?.path.hasPrefix("/Library/") == true ||
            trashed.deletingLastPathComponent().path != URL.homeDirectory.appending(path: ".Trash").path
    }
}

package struct Journal: Sendable {
    private let file: URL
    package var directory: URL { file.deletingLastPathComponent() }
    private let pending: URL

    package init(directory: URL = URL.applicationSupportDirectory.appending(path: "DevHarbor")) {
        file = directory.appending(path: "history.json")
        pending = directory.appending(path: "pending", directoryHint: .isDirectory)
    }

    private func pendingFiles() throws -> [URL] {
        do {
            return try FileManager.default.contentsOfDirectory(at: pending, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "json" && UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil }
        } catch CocoaError.fileReadNoSuchFile { return [] }
    }

    package func load() throws -> [Receipt] {
        var history: [Receipt]
        do { history = try JSONDecoder().decode([Receipt].self, from: Data(contentsOf: file)) }
        catch CocoaError.fileReadNoSuchFile { history = [] }
        var ids = Set(history.map(\.id))
        var recent: [Receipt] = []
        for url in try pendingFiles() {
            let item = try JSONDecoder().decode(Receipt.self, from: Data(contentsOf: url))
            if ids.insert(item.id).inserted { recent.append(item) }
        }
        return recent.sorted { $0.date > $1.date } + history
    }

    package func prepare() throws {
        _ = try load()
        try FileManager.default.createDirectory(at: pending, withIntermediateDirectories: true)
        guard FileManager.default.isWritableFile(atPath: pending.path) else {
            throw HarborError("Нет доступа к папке истории.")
        }
    }

    // Each completed move survives a quit before the batch is consolidated.
    package func record(_ receipt: Receipt) throws {
        let path = pending.appending(component: receipt.id.uuidString + ".json")
        try JSONEncoder().encode(receipt).write(to: path, options: .atomic)
    }

    /// Called after prepare(). Include a completed move even if writing its pending receipt failed.
    package func consolidate(_ completed: [Receipt]) throws {
        let saved = try load()
        let existing = Set(saved.map(\.id))
        try write(completed.filter { !existing.contains($0.id) } + saved)
    }

    package func save(_ history: [Receipt]) throws {
        try prepare()
        try write(history)
    }

    private func write(_ history: [Receipt]) throws {
        let files = try pendingFiles()
        let ids = Set(history.map(\.id.uuidString))
        try JSONEncoder().encode(history).write(to: file, options: .atomic)
        for url in files where history.isEmpty || ids.contains(url.deletingPathExtension().lastPathComponent) {
            try FileManager.default.removeItem(at: url)
        }
    }
}
