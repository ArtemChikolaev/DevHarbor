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
            return files.map { folder.appending(component: $0.lastPathComponent) }.filter { linked($0, to: app, home: home) }
        }
    }

    static func linked(_ plist: URL, to app: Application, home: URL) -> Bool {
        linked(plist, toBundle: app.url) ||
            supportAgent(plist, original: plist, bundle: app.url, id: app.bundleID, home: home)
    }

    // User agents may point to a helper installed with the app's data (e.g. Steam).
    // Require both an app-specific path and a matching label, including during restore.
    static func supportAgent(_ plist: URL, original: URL, bundle: URL, id: String, home: URL) -> Bool {
        let name = bundle.deletingPathExtension().lastPathComponent
        var st = stat()
        guard name.count > 2, !name.hasPrefix("."), !id.lowercased().hasPrefix("com.apple."),
              original.deletingLastPathComponent().path == home.appending(path: "Library/LaunchAgents").path,
              let program = program(in: plist, allowCaseVariation: true),
              lstat(plist.path, &st) == 0, st.st_uid == getuid(), st.st_mode & 0o022 == 0,
              let data = try? Data(contentsOf: plist),
              let config = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let label = config["Label"] as? String, label + ".plist" == original.lastPathComponent,
              label == id || label.hasPrefix(id + ".") ||
                (label.hasPrefix(id) && label.hasSuffix("." + URL(filePath: program).lastPathComponent))
        else { return false }
        let support = home.appending(path: "Library/Application Support")
        return [name, id].contains { program.hasPrefix(support.appending(component: $0).path + "/") }
    }

    static func linked(_ plist: URL, toBundle bundle: URL) -> Bool {
        guard let program = program(in: plist) else { return false }
        return program.hasPrefix(bundle.path + "/Contents/")
    }

    static func program(in plist: URL, allowCaseVariation: Bool = false) -> String? {
        var info = stat()
        guard plist.pathExtension == "plist", plist.resolvingSymlinksInPath().path == plist.path,
              lstat(plist.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size < 1_048_576,
              let data = try? Data(contentsOf: plist),
              let service = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let program = service["Program"] as? String ?? (service["ProgramArguments"] as? [String])?.first,
              program.hasPrefix("/") else { return nil }
        let url = URL(filePath: program)
        guard url.standardizedFileURL.path == program else { return nil }
        let resolved = url.resolvingSymlinksInPath().path
        if resolved != program {
            guard allowCaseVariation, resolved.lowercased() == program.lowercased() else { return nil }
            var part = url
            while part.path != "/" {
                guard lstat(part.path, &info) == 0, info.st_mode & S_IFMT != S_IFLNK else { return nil }
                part.deleteLastPathComponent()
            }
        }
        return program
    }
}
