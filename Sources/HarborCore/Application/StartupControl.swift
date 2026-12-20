import Foundation

package struct StartupAgent: Sendable, Equatable {
    package let label: String
    package let enabled: Bool
    let snapshot: Data
}

package struct StartupControl: Sendable {
    private let run: @Sendable ([String]) throws -> String
    private var domain: String { "gui/\(getuid())" }

    package init() {
        run = { arguments in
            let process = Process()
            process.executableURL = URL(filePath: "/bin/launchctl")
            process.arguments = arguments
            return String(decoding: try LocalCommands.output(process), as: UTF8.self)
        }
    }

    package init(run: @escaping @Sendable ([String]) throws -> String) { self.run = run }

    func overrides() throws -> [String: Bool] {
        let lines = try run(["print-disabled", domain]).split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let unknown = HarborError("Не удалось прочитать состояние автозапуска.")
        guard lines.first == "disabled services = {", lines.last == "}" else { throw unknown }
        var values: [String: Bool] = [:]
        for line in lines.dropFirst().dropLast() {
            let pair = line.components(separatedBy: " => ")
            guard pair.count == 2, pair[0].hasPrefix("\""), pair[0].hasSuffix("\""),
                  ["enabled", "disabled"].contains(pair[1]) else { throw unknown }
            let key = String(pair[0].dropFirst().dropLast())
            guard values[key] == nil else { throw unknown }
            values[key] = pair[1] == "enabled"
        }
        return values
    }

    func agent(_ url: URL, home: URL, overrides: [String: Bool]) -> StartupAgent? {
        var info = stat()
        guard url.deletingLastPathComponent().path == home.appending(path: "Library/LaunchAgents").path,
              url.pathExtension == "plist", (try? Trash().identity(url)) != nil,
              lstat(url.path, &info) == 0, info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFREG,
              info.st_mode & 0o022 == 0, info.st_size < 1_048_576,
              let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let label = plist["Label"] as? String, label + ".plist" == url.lastPathComponent,
              label.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9._-]*\z"#, options: .regularExpression) != nil,
              !label.lowercased().hasPrefix("com.apple."),
              (plist["Disabled"] == nil || plist["Disabled"] is Bool),
              let program = plist["Program"] as? String ?? (plist["ProgramArguments"] as? [String])?.first,
              program.hasPrefix("/") else { return nil }
        let enabled = overrides[label] ?? !(plist["Disabled"] as? Bool ?? false)
        return StartupAgent(label: label, enabled: enabled, snapshot: data)
    }

    package func toggle(_ item: Candidate, home: URL = .homeDirectory) throws {
        guard let previous = item.agent, case .trash(let url, let key) = item.operation,
              try Trash().identity(url) == key,
              agent(url, home: home, overrides: try overrides()) == previous else {
            throw HarborError("Агент или состояние автозапуска изменились. Обновите список.")
        }
        _ = try run([previous.enabled ? "disable" : "enable", domain + "/" + previous.label])
        guard try overrides()[previous.label] == !previous.enabled else {
            throw HarborError("macOS не подтвердила изменение. Проверьте настройки объектов входа.")
        }
    }
}
