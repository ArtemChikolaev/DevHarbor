import Foundation

/// Only called for confirmed app bundles and their selected launch items.
/// Finder handles authorization. The path is data, never AppleScript source.
package enum FinderTrash {
    static let script = """
        on run argv
            set sourceItem to POSIX file (item 1 of argv) as alias
            try
                with timeout of 180 seconds
                    if (count of argv) is 2 then set destinationFolder to POSIX file (item 2 of argv) as alias
                    tell application id "com.apple.finder"
                        -- Finder owns the authentication prompt. Activation is asynchronous.
                        if not frontmost then
                            activate
                            repeat 50 times
                                if frontmost then exit repeat
                                delay 0.02
                            end repeat
                        end if
                        if (count of argv) is 1 then
                            set movedItem to delete sourceItem
                        else
                            set movedItem to move sourceItem to destinationFolder without replacing
                        end if
                    end tell
                end timeout
                return POSIX path of (movedItem as alias)
            on error messageText number code
                return "error " & code
            end try
        end run
        """

    package static func move(_ source: URL) throws -> URL {
        try run([source.path])
    }

    static func restore(_ source: URL, to target: URL) throws {
        guard source.lastPathComponent == target.lastPathComponent else {
            throw HarborError("Имя в Корзине изменилось. Верните объект через Finder.")
        }
        let result = try run([source.path, target.deletingLastPathComponent().path])
        guard result.path == target.path else {
            throw HarborError("Проверьте расположение возвращённого объекта в Finder.")
        }
    }

    private static func run(_ paths: [String]) throws -> URL {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/osascript")
        process.arguments = ["-e", script] + paths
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
            throw HarborError("Finder не подтвердил перенос (\(response)). Проверьте исходную папку и Корзину.")
        }
    }
}
