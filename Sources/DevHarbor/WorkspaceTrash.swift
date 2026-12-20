import AppKit
import HarborCore

enum WorkspaceTrash {
    @MainActor static func move(_ source: URL, expected: Identity) async throws -> URL {
        guard try Trash().identity(source) == expected else {
            throw HarborError("Объект изменился. Обновите список.")
        }
        do {
            let moved = try await NSWorkspace.shared.recycle([source])
            guard let target = moved.first(where: { $0.key.path == source.path })?.value else {
                throw HarborError("Проверьте расположение файла через Finder.")
            }
            return target
        } catch {
            if (error as NSError).code == NSUserCancelledError {
                throw HarborError("Перемещение отменено.")
            }
            throw HarborError("\(error.localizedDescription)\nЕсли macOS ограничивает доступ, откройте объект через лупу в Finder или используйте деинсталлятор разработчика.")
        }
    }
}
