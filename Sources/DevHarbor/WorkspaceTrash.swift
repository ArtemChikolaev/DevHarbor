import AppKit
import HarborCore

enum WorkspaceTrash {
    static func move(_ source: URL, expected: Identity) async throws -> URL {
        try await move(source, expected: expected, recycle: recycle, finder: FinderTrash.move)
    }

    @MainActor private static func recycle(_ source: URL) async throws -> URL {
        let moved = try await NSWorkspace.shared.recycle([source])
        guard let target = moved.first(where: { $0.key.path == source.path })?.value else {
            throw HarborError("Проверьте расположение файла через Finder.")
        }
        return target
    }

    static func move(_ source: URL, expected: Identity,
                     recycle: @Sendable (URL) async throws -> URL,
                     finder: @Sendable (URL) throws -> URL) async throws -> URL {
        let trash = Trash()
        guard try trash.identity(source) == expected else {
            throw HarborError("Объект изменился. Обновите список.")
        }
        do {
            return try await recycle(source)
        } catch {
            let failure = error as NSError
            if failure.domain == NSCocoaErrorDomain && failure.code == NSUserCancelledError {
                throw HarborError("Перемещение отменено.")
            }
            guard denied(failure) else { throw error }
            // Never retry on cancellation, a missing source or a replacement at the same path.
            try Task.checkCancellation()
            guard try trash.identity(source) == expected else {
                throw HarborError("Объект изменился. Обновите список.")
            }
            let target = try finder(source)
            var info = stat()
            guard lstat(source.path, &info) == -1, errno == ENOENT,
                  target.deletingLastPathComponent().path == URL.homeDirectory.appending(path: ".Trash").path,
                  (try? trash.identity(target)) == expected else {
                throw HarborError("Не удалось подтвердить перенос. Проверьте Корзину в Finder. Остальные файлы сохранены.")
            }
            return target
        }
    }

    private static func denied(_ error: NSError) -> Bool {
        switch error.domain {
        case NSCocoaErrorDomain: [NSFileWriteNoPermissionError, NSFileReadNoPermissionError].contains(error.code)
        case NSPOSIXErrorDomain: [Int(EPERM), Int(EACCES)].contains(error.code)
        case NSOSStatusErrorDomain: [-54, -5000].contains(error.code)
        default: false
        }
    }
}
