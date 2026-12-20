import Foundation

/// Only called for confirmed app bundles and their selected launch items.
/// Finder handles authorization. The path is data, never AppleScript source.
package enum FinderTrash {
    static let script = """
        on run argv
            set sourceItem to POSIX file (item 1 of argv) as alias
            try
                with timeout of 180 seconds
                    tell application "Finder" to set movedItem to delete sourceItem
                end timeout
                return POSIX path of (movedItem as alias)
            on error messageText number code
                return "error " & code
            end try
        end run
        """

    package static func move(_ source: URL) throws -> URL {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/osascript")
        process.arguments = ["-e", script, source.path]
        let data = try LocalCommands.output(process, timeout: .seconds(200))
        let response = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
        switch response {
        case "error -128":
            throw HarborError("Перемещение в Finder отменено.")
        case "error -1743":
            throw HarborError("Нет доступа к Finder. Разрешите DevHarbor управлять Finder в настройках «Конфиденциальность и безопасность» → «Автоматизация» и повторите попытку.")
        case let path where path.hasPrefix("/"):
            return URL(filePath: path)
        default:
            throw HarborError("Finder не подтвердил перенос (\(response)). Проверьте Корзину. Для программ со службами используйте деинсталлятор разработчика.")
        }
    }
}
