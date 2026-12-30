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
        let target: URL
        do {
            target = try await recycle(source)
        } catch {
            guard let refusal = MoveRefusal.classify(error) else { throw error }
            guard refusal == .permission else { throw refusal }
            // Never retry on cancellation, a missing source or a replacement at the same path.
            try Task.checkCancellation()
            guard try trash.identity(source) == expected else {
                throw HarborError("Объект изменился. Обновите список.")
            }
            target = try finder(source)
        }
        var info = stat()
        guard lstat(source.path, &info) == -1, errno == ENOENT,
              target.deletingLastPathComponent().path == URL.homeDirectory.appending(path: ".Trash").path,
              (try? trash.identity(target)) == expected else {
            throw HarborError("Не удалось подтвердить перенос. Проверьте Корзину в Finder. Остальные файлы сохранены.")
        }
        return target
    }
}
