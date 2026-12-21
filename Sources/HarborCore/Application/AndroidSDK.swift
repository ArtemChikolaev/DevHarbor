import Foundation

/// Only versioned SDK components. Leave the emulator, CLI and platform-tools installed.
struct AndroidSDK {
    let home: URL
    let cli: any CommandRunning

    private static let groups = [
        "system-images": "Системные образы", "ndk": "NDK", "build-tools": "Build-tools",
        "platforms": "Platforms", "sources": "Sources", "cmake": "CMake"
    ]
    private var sdk: URL { home.appending(path: "Library/Android/sdk") }
    private var base: URL { home.appending(path: ".android/avd") }

    static func imagePaths(in device: URL) throws -> [String] {
        let config = device.appending(path: "config.ini")
        _ = try Trash().identity(config)
        return try String(contentsOf: config, encoding: .utf8).split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.split(separator: "=", maxSplits: 1)
            guard parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces).hasPrefix("image.sysdir.") else { return nil }
            return parts[1].trimmingCharacters(in: .whitespaces)
        }
    }

    private struct Images {
        var devices: [Identity: Set<String>] = [:]
        var incomplete = false
    }

    // Include unregistered AVDs. A missing or unreadable configuration is not proof of disuse.
    private func imageUsers() throws -> Images {
        let names = try String(decoding: cli.run(.android, ["list", "avd", "-c"]), as: UTF8.self)
        var devices = Set(names.split(whereSeparator: \.isNewline).map(String.init))
        do {
            for file in try FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)
                where ["ini", "avd"].contains(file.pathExtension) {
                devices.insert(file.deletingPathExtension().lastPathComponent)
            }
        } catch CocoaError.fileReadNoSuchFile where devices.isEmpty { return Images() }
        var result = Images()
        for name in devices {
            guard Resources.validAVDName(name) else { result.incomplete = true; continue }
            let folder = base.appending(path: name + ".avd")
            let ini = base.appending(path: name + ".ini")
            guard (try? Trash().identity(ini)) != nil, Resources.standardPath(ini, folder),
                  let paths = try? Self.imagePaths(in: folder), !paths.isEmpty else {
                result.incomplete = true
                continue
            }
            for path in paths {
                let url = URL(filePath: path, relativeTo: sdk.appending(path: "", directoryHint: .isDirectory))
                    .standardizedFileURL
                guard url.path.hasPrefix(sdk.path + "/system-images/"),
                      let key = try? Trash().identity(url) else { result.incomplete = true; continue }
                result.devices[key, default: []].insert(name)
            }
        }
        return result
    }

    private struct Package {
        let id: String
        let group: String
        let version: String
        let url: URL
        let image: Bool
    }

    private func installed() throws -> [Package] {
        let data = try cli.run(.sdk, ["--list_installed"])
        var seen = Set<String>()
        return String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            guard fields.count == 4 else { return nil }
            let id = fields[0], parts = id.components(separatedBy: ";")
            let image = parts[0] == "system-images"
            guard let group = Self.groups[parts[0]], parts.count == (image ? 4 : 2),
                  parts.allSatisfy(Resources.validAVDName), fields[3] == parts.joined(separator: "/"),
                  seen.insert(id).inserted else { return nil }
            return Package(id: id, group: group, version: fields[1], url: sdk.appending(path: fields[3]), image: image)
        }
    }

    func packages(open: OpenFiles) throws -> Findings {
        let packages = try installed()
        var result = Findings()
        var usage = Images()
        if packages.contains(where: \.image) {
            do { usage = try imageUsers() }
            catch { try Task.checkCancellation(); usage.incomplete = true }
            if usage.incomplete {
                result.notes.append("Не все конфигурации AVD удалось проверить. Удаление образов заблокировано.")
            }
        }
        for package in packages {
            try Task.checkCancellation()
            do {
                result.items.append(try candidate(package, usage: usage, scanner: DiskScanner(checking: open)))
            } catch {
                try Task.checkCancellation()
                result.notes.append("\(package.id) • \(error.localizedDescription)")
            }
        }
        return result
    }

    private func candidate(_ package: Package, usage: Images, scanner: any Measuring) throws -> Candidate {
        let url = package.url
        let key = try Trash().identity(url)
        let manifest = try Trash().identity(url.appending(path: "package.xml"))
        let scan = try scanner.size(url)
        let users = usage.devices[key, default: []].sorted()
        let title = package.id.components(separatedBy: ";").dropFirst().joined(separator: " · ")
        let reason: String?
        if !users.isEmpty { reason = "Нужен AVD" }
        else if package.image && usage.incomplete { reason = "Проверьте AVD" }
        else { reason = scan.cleanupBlock }
        return Candidate(title: title, subtitle: users.isEmpty ? package.id : "AVD • " + users.joined(separator: ", "),
                         icon: package.image ? "opticaldisc" : "shippingbox", bytes: scan.bytes, risk: .permanent,
                         operation: .sdk(package.id), managedPaths: [url], activity: .modified(scan.newestModification),
                         cacheGroup: package.group, deviceFiles: [key, manifest], blockedReason: reason,
                         sdkVersion: package.version, sdkUsers: users, revision: scan.revision)
    }

    func uninstall(_ item: Candidate, id: String, willDelete: () throws -> Void) throws {
        guard let package = try installed().first(where: { $0.id == id }) else {
            throw HarborError("Пакет SDK больше не установлен.")
        }
        let usage = package.image ? try imageUsers() : Images()
        let current = try candidate(package, usage: usage, scanner: DiskScanner(checking: OpenFiles()))
        guard current.blockedReason == nil, current.deviceFiles == item.deviceFiles,
              current.revision == item.revision, current.sdkVersion == item.sdkVersion,
              current.activity == item.activity, current.bytes == item.bytes else {
            throw HarborError("Пакет изменился или используется. Обновите список.")
        }
        try willDelete()
        _ = try cli.run(.sdk, ["--uninstall", package.id])
        guard Resources.absent(package.url.appending(path: "package.xml")), try !installed().contains(where: { $0.id == id }) else {
            throw HarborError("SDK Manager не подтвердил удаление пакета. Обновите список.")
        }
    }
}
