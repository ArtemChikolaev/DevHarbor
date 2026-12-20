import Foundation

/// A receipt can have a different identifier from the bundle. Such matches
/// are only suggestions and never grant permission to remove anything.
enum Installation {
    static func packageID(for app: Application) -> String? {
        guard app.url.path.hasPrefix("/Applications/") else { return nil }
        let task = Process()
        task.executableURL = URL(filePath: "/usr/sbin/pkgutil")
        task.arguments = ["--file-info-plist", app.url.path]
        guard let data = try? LocalCommands.output(task),
              let receipt = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              receipt["path"] as? String == app.url.path, let entries = receipt["path-info"] as? [[String: Any]],
              entries.count == 1, let id = entries.first?["pkgid"] as? String,
              id != app.bundleID, !id.lowercased().hasPrefix("com.apple."),
              id.range(of: #"^[a-zA-Z0-9_-]+(\.[a-zA-Z0-9_-]+)+\z"#, options: .regularExpression) != nil,
              id.split(separator: ".").last == app.bundleID.split(separator: ".").last else { return nil }
        return id
    }

    static func services(for app: Application, home: URL) -> [URL] {
        let folders = [URL(filePath: "/Library/LaunchDaemons"), URL(filePath: "/Library/LaunchAgents"),
                       home.appending(path: "Library/LaunchAgents")]
        return folders.flatMap { folder -> [URL] in
            guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            else { return [] }
            return files.map { folder.appending(component: $0.lastPathComponent) }.filter { linked($0, to: app) }
        }
    }

    static func linked(_ plist: URL, to app: Application) -> Bool {
        linked(plist, toBundle: app.url)
    }

    static func linked(_ plist: URL, toBundle bundle: URL) -> Bool {
        guard let program = program(in: plist) else { return false }
        return program.hasPrefix(bundle.path + "/Contents/")
    }

    static func program(in plist: URL) -> String? {
        var info = stat()
        guard plist.pathExtension == "plist", plist.resolvingSymlinksInPath().path == plist.path,
              lstat(plist.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size < 1_048_576,
              let data = try? Data(contentsOf: plist),
              let service = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let program = service["Program"] as? String ?? (service["ProgramArguments"] as? [String])?.first,
              program.hasPrefix("/") else { return nil }
        let url = URL(filePath: program)
        guard url.standardizedFileURL.path == program, url.resolvingSymlinksInPath().path == program else { return nil }
        return program
    }
}
