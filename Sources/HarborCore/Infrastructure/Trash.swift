import Foundation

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
        guard !receipt.restored, let source = receipt.trashed, let target = receipt.original,
              target.isFileURL, target.path == target.standardizedFileURL.path,
              source.deletingLastPathComponent().path == home.appending(path: ".Trash").path,
              Inventory.knownCache(target, home: home) || JunkFinder.canRestore(target, home: home) ||
              [home.appending(path: "Library"), home.appending(path: "Applications"), URL(filePath: "/Applications")]
                .contains(where: { target.path.hasPrefix($0.path + "/") }),
              let expected = receipt.identity, try identity(source) == expected else {
            throw HarborError("Не удалось подтвердить путь или найти объект в Корзине. Проверьте его через Finder.")
        }
        let parent = target.deletingLastPathComponent()
        guard parent.resolvingSymlinksInPath().path == parent.path,
              !FileManager.default.fileExists(atPath: target.path) else {
            throw HarborError("Исходный путь занят или изменился. Восстановите файл вручную через Finder.")
        }
        try FileManager.default.moveItem(at: source, to: target)
    }
}

package struct Journal: Sendable {
    private let file: URL

    package init(directory: URL = URL.applicationSupportDirectory.appending(path: "DevHarbor")) {
        file = directory.appending(path: "history.json")
    }

    package func load() throws -> [Receipt] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        return try JSONDecoder().decode([Receipt].self, from: Data(contentsOf: file))
    }

    package func save(_ history: [Receipt]) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try JSONEncoder().encode(history).write(to: file, options: .atomic)
    }
}
