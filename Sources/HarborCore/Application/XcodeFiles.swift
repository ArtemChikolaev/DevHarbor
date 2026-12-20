import Foundation

package enum XcodeKind: String, Sendable {
    case archive = "Архивы"
    case support = "DeviceSupport"
}

enum XcodeFiles {
    static let base = "Library/Developer/Xcode/"
    static let platforms = ["iOS", "watchOS", "tvOS", "visionOS", "xrOS"]
    static let roots = ["Archives"] + platforms.map { $0 + " DeviceSupport" }

    static func kind(_ url: URL, home: URL) -> XcodeKind? {
        let root = home.appending(path: base).path + "/"
        guard url.path.hasPrefix(root) else { return nil }
        let parts = url.path.dropFirst(root.count).split(separator: "/").map(String.init)
        guard let first = parts.first, roots.contains(first) else { return nil }
        if first == "Archives" {
            guard parts.count == 2 || (parts.count == 3 && dateFolder(parts[1])),
                  url.pathExtension == "xcarchive" else { return nil }
            return .archive
        }
        guard parts.count == 2, version(parts[1]) != nil else { return nil }
        return .support
    }

    private static func dateFolder(_ name: String) -> Bool {
        name.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil
    }

    private static func version(_ name: String) -> String? {
        guard let range = name.range(of: #"(?:^| )\d{1,2}\.\d{1,2}(?:\.\d{1,2})?(?= |$)"#, options: .regularExpression)
        else { return nil }
        return name[range].trimmingCharacters(in: .whitespaces)
    }

    private static func archiveInfo(_ folder: URL) -> (String, String)? {
        let file = folder.appending(path: "Info.plist")
        var info = stat()
        guard (try? Trash().identity(file)) != nil, lstat(file.path, &info) == 0,
              info.st_mode & S_IFMT == S_IFREG, info.st_size < 2_000_000,
              let data = try? Data(contentsOf: file),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let props = plist["ApplicationProperties"] as? [String: Any] else { return nil }
        let name = (plist["Name"] as? String) ?? (props["CFBundleIdentifier"] as? String) ?? folder.deletingPathExtension().lastPathComponent
        let version = props["CFBundleShortVersionString"] as? String ?? "—"
        let build = props["CFBundleVersion"] as? String ?? "—"
        let symbols = folder.appending(path: "dSYMs")
        let warning = FileManager.default.fileExists(atPath: symbols.path) ? "Есть dSYM для расшифровки сбоев" : "Сохраните нужную сборку"
        return ("\(name) • \(version) (\(build))", warning + " • " + folder.deletingLastPathComponent().lastPathComponent)
    }

    static func rules(home: URL, notes: inout [String]) throws -> [Inventory.Rule] {
        let root = home.appending(path: base)
        var rules: [Inventory.Rule] = []
        func directories(_ url: URL) -> [URL] {
            if Resources.absent(url) { return [] }
            guard (try? Trash().identity(url)) != nil,
                  let list = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil,
                                                                           options: .skipsHiddenFiles) else {
                notes.append("Пропущено • " + url.path)
                return []
            }
            return list.map { url.appending(component: $0.lastPathComponent, directoryHint: .isDirectory) }.filter {
                var info = stat()
                return lstat($0.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR && (try? Trash().identity($0)) != nil
            }
        }
        for area in roots {
            let folders = directories(root.appending(path: area))
            let paths = area == "Archives" ? folders.flatMap { dateFolder($0.lastPathComponent) ? directories($0) : [$0] } : folders
            for folder in paths {
                try Task.checkCancellation()
                guard let kind = kind(folder, home: home) else { continue }
                let path = String(folder.path.dropFirst(home.path.count + 1))
                switch kind {
                case .archive:
                    guard let (title, note) = archiveInfo(folder) else {
                        notes.append("Архив без сведений о приложении • " + folder.lastPathComponent)
                        continue
                    }
                    rules.append(.init(path, title, note, "archivebox.fill", .data, group: "Xcode · Архивы"))
                case .support:
                    let os = area.components(separatedBy: " ")[0]
                    let name = folder.lastPathComponent
                    rules.append(.init(path, name, "Символы для отладки устройств • \(os)", "iphone", .data,
                                       group: "DeviceSupport · \(os) " + (version(name) ?? "")))
                }
            }
        }
        return rules
    }
}
