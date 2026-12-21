import Foundation

package struct Resources: Sendable {
    let cli: any CommandRunning
    private let home: URL

    let runtimeCheckDelays: [Duration]
    let assetRoot: URL

    package init(cli: any CommandRunning = LocalCommands(), home: URL = .homeDirectory,
                 runtimeCheckDelays: [Duration] = [.milliseconds(250), .milliseconds(500), .seconds(1),
                                                   .seconds(2), .seconds(3), .seconds(5)],
                 assetRoot: URL = RuntimeAsset.root) {
        self.runtimeCheckDelays = runtimeCheckDelays
        self.assetRoot = assetRoot
        self.cli = cli
        self.home = home
    }

    struct Devices: Decodable {
        struct Device: Decodable {
            let name: String
            let state: String
            let udid: UUID
            let dataPathSize: Int64?
            let isAvailable: Bool?
            let lastBootedAt: String?
            let availabilityError: String?
        }
        let devices: [String: [Device]]
    }

    private func apple(matching id: UUID? = nil, includingActive: Bool = false) throws -> [Candidate] {
        let data = try cli.run(.simulator, ["list", "devices", "-j"])
        let groups = try JSONDecoder().decode(Devices.self, from: data).devices
        return groups.flatMap { runtime, devices -> [Candidate] in
            let parts = (runtime.split(separator: ".").last.map(String.init) ?? runtime).split(separator: "-")
            let system = [String(parts.first ?? ""), parts.dropFirst().joined(separator: ".")].joined(separator: " ")
            return devices.filter { (includingActive || $0.state == "Shutdown") && (id == nil || id == $0.udid) }.map { device in
                let missing = device.isAvailable == false &&
                    device.availabilityError?.localizedCaseInsensitiveContains("runtime profile not found") == true
                let state = missing ? " • нет рантайма" : (device.isAvailable == false ? " • недоступен" : "")
                let folder = home.appending(path: "Library/Developer/CoreSimulator/Devices/\(device.udid.uuidString)/data")
                let activity = device.lastBootedAt.flatMap(Self.timestamp).map { Activity($0, source: .launch) }
                    ?? Self.modified(folder).map { Activity($0, source: .bootUnknown) }
                return Candidate(title: device.name, subtitle: system + state + (includingActive ? " • " + device.udid.uuidString.prefix(8) : ""),
                                 icon: "iphone", bytes: device.dataPathSize,
                                 risk: .permanent, operation: .simulator(device.udid), managedPaths: [folder.deletingLastPathComponent()],
                                 activity: activity, missingRuntime: missing,
                                 blockedReason: device.state != "Shutdown" ? (device.state == "Booted" ? "Запущен" : device.state) :
                                    (device.isAvailable == false && !missing ? "Нет доступа" : nil), runtimeID: runtime)
            }
        }
    }

    private static func modified(_ url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    static func timestamp(_ text: String) -> Date? {
        let iso = ISO8601DateFormatter()
        if let date = iso.date(from: text) { return date }
        iso.formatOptions.insert(.withFractionalSeconds)
        return iso.date(from: text)
    }

    static func validAVDName(_ name: String) -> Bool {
        name.range(of: #"^[a-zA-Z0-9_][a-zA-Z0-9_.-]*\z"#, options: .regularExpression) != nil
    }

    static func standardPath(_ ini: URL, _ folder: URL) -> Bool {
        guard let config = try? String(contentsOf: ini, encoding: .utf8) else { return false }
        let paths = config.split(whereSeparator: \.isNewline).filter {
            $0.trimmingCharacters(in: .whitespaces).range(of: #"^path(?:\s|=|:)"#, options: .regularExpression) != nil
        }
        return paths == ["path=" + folder.path]
    }

    private func deviceNames() throws -> [String] {
        let data = try cli.run(.android, ["list", "avd", "-c"])
        return String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init)
    }

    private func devices(matching target: String? = nil, open: OpenFiles) throws -> Findings {
        let scanner = DiskScanner(checking: open, captureDevice: true)
        let base = home.appending(path: ".android/avd")
        var result = Findings()
        for name in try deviceNames() {
            guard Self.validAVDName(name), target == nil || name == target else { continue }
            let url = base.appending(path: name + ".avd")
            let ini = base.appending(path: name + ".ini")
            guard let configKey = try? Trash().identity(ini), Self.standardPath(ini, url),
                  let deviceKey = try? Trash().identity(url),
                  let files = try? FileManager.default.contentsOfDirectory(atPath: url.path) else {
                result.notes.append("\(name) • нестандартный путь AVD или нет доступа.")
                continue
            }
            let locked = files.contains(where: { $0.hasSuffix(".lock") })
            if locked {
                result.notes.append("\(name) • есть файлы блокировки. Проверьте устройство в Android Studio.")
            }
            let boot = Self.modified(url.appending(path: "bootcompleted.ini"))
            let activity = boot.map { Activity($0, source: .launch) }
                ?? Self.modified(url).map { Activity($0, source: .modified) }
            var scan = try scanner.measure(url)
            var info = stat()
            guard lstat(ini.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
                result.notes.append("\(name) • файл конфигурации изменился.")
                continue
            }
            scan.deviceContents[ini.path] = FileState(info)
            let paths = try? AndroidSDK.imagePaths(in: url)
            let reason: String?
            if locked { reason = "Блокировка AVD" }
            else if paths == nil || info.st_uid != getuid() { reason = "Проверьте INI" }
            else if open.contains(info) { reason = "Используется" }
            else { reason = scan.cleanupBlock }
            let image = paths?.first?.split(separator: "/").suffix(3).joined(separator: "/")
            let data = scan.children.filter { $0.url.lastPathComponent.hasPrefix("userdata") }
                .reduce(Int64(0)) { $0 + $1.bytes }
            result.items.append(Candidate(title: name.replacingOccurrences(of: "_", with: " "),
                                          subtitle: image ?? "Android • AVD", icon: "smartphone", bytes: scan.bytes,
                                          risk: .permanent, operation: .android(name), managedPaths: [url, ini], activity: activity,
                                          cacheGroup: "Виртуальные устройства", deviceFiles: [deviceKey, configKey],
                                          deviceContents: scan.deviceContents, blockedReason: reason,
                                          snapshotBytes: scan.children.first { $0.url.lastPathComponent == "snapshots" }?.bytes,
                                          dataBytes: data, imagePaths: paths ?? []))
        }
        return result
    }

    package func simulators(includingActive: Bool = false) throws -> Findings {
        var result = Findings()
        do { result.items = try apple(includingActive: includingActive) }
        catch {
            try Task.checkCancellation()
            result.notes.append("Xcode • \(error.localizedDescription)")
        }
        result.items.sort { ($0.bytes ?? 0) > ($1.bytes ?? 0) }
        return result
    }

    private var sdk: AndroidSDK { AndroidSDK(home: home, cli: cli) }

    package func android() throws -> Findings {
        var result = Findings()
        let open = try OpenFiles()
        do { result = try devices(open: open) }
        catch {
            try Task.checkCancellation()
            result.notes.append("AVD • \(error.localizedDescription)")
        }
        do {
            let packages = try sdk.packages(open: open)
            result.items += packages.items
            result.notes += packages.notes
        } catch {
            try Task.checkCancellation()
            result.notes.append("SDK • \(error.localizedDescription)")
        }
        result.items.sort { ($0.bytes ?? 0) > ($1.bytes ?? 0) }
        return result
    }

    private struct Image: Decodable {
        let ID: String
        let Repository: String
        let Tag: String
        let Size: String
        let CreatedAt: String?
    }

    package func docker() throws -> Findings { try docker(summary: true) }

    private func listedImages() throws -> [Image] {
        let data = try cli.run(.docker, ["image", "ls", "--no-trunc", "--format", "{{json .}}"])
        return try data.split(separator: 10).map { try JSONDecoder().decode(Image.self, from: Data($0)) }
    }

    private func docker(summary: Bool) throws -> Findings {
        let images = try listedImages()
        var result = Findings()
        let usage = images.isEmpty ? nil : try? dockerSpace()
        try Task.checkCancellation()
        if summary { result.buildCacheSize = try? buildCache() }
        try Task.checkCancellation()
        if usage == nil && !images.isEmpty {
            result.notes.append("Docker не вернул сведения о контейнерах. Удаление недоступно. Проверьте docker system df -v.")
        }
        let timestamp = DateFormatter()
        timestamp.locale = Locale(identifier: "en_US_POSIX")
        timestamp.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        for (id, matching) in Dictionary(grouping: images, by: \.ID) {
            guard id.range(of: #"^sha256:[a-f0-9]{64}\z"#, options: .regularExpression) != nil,
                  let first = matching.first else { continue }
            let names = matching.map { $0.Repository == "<none>" ? "Без тега" : "\($0.Repository):\($0.Tag)" }
            let tags = Set(names).count
            let detail = usage?.info(for: id, tags: tags)
            let reason: String?
            if tags > 1 { reason = "Несколько тегов" }
            else if let detail { reason = detail.containers > 0 ? "Есть контейнеры" : nil }
            else { reason = "Нет сведений" }
            let created = first.CreatedAt.flatMap { timestamp.date(from: String($0.prefix(25))) }
            result.items.append(Candidate(title: names.sorted().joined(separator: ", "),
                                          subtitle: "\(first.Size) • \(id.prefix(19))", icon: "shippingbox.fill",
                                          bytes: nil, risk: .permanent, operation: .image(id),
                                          activity: created.map { Activity($0, source: .created) }, blockedReason: reason, dockerInfo: detail))
        }
        result.items.sort { $0.title < $1.title }
        return result
    }

    static func absent(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == -1 && errno == ENOENT
    }

    func delete(_ item: Candidate, willDelete: () throws -> Void = {}) throws {
        switch item.operation {
        case .runtime:
            try requestRuntimeDeletion(item, willDelete: willDelete)
        case .simulator(let uuid):
            guard try apple(matching: uuid).contains(where: {
                $0.operation == item.operation && $0.activity == item.activity && $0.blockedReason == nil &&
                    $0.runtimeID == item.runtimeID && $0.missingRuntime == item.missingRuntime && $0.title == item.title && $0.bytes == item.bytes
            }) else {
                throw HarborError("Состояние симулятора или его среды изменилось. Обновите список.")
            }
            try willDelete()
            _ = try cli.run(.simulator, ["delete", uuid.uuidString])
            let data = try cli.run(.simulator, ["list", "devices", "-j"])
            guard try !JSONDecoder().decode(Devices.self, from: data).devices.values.contains(where: {
                $0.contains { $0.udid == uuid }
            }) else { throw HarborError("Xcode не подтвердил удаление устройства. Обновите список.") }
        case .android(let name):
            guard item.blockedReason == nil, !item.deviceContents.isEmpty,
                  let current = try devices(matching: name, open: OpenFiles()).items.first,
                  current.blockedReason == nil, current.activity == item.activity,
                  current.deviceFiles == item.deviceFiles, current.deviceContents == item.deviceContents,
                  current.bytes == item.bytes else {
                throw HarborError("AVD изменился, запущен или недоступен. Обновите список.")
            }
            try willDelete()
            _ = try cli.run(.android, ["delete", "avd", "-n", name])
            let base = home.appending(path: ".android/avd")
            guard try !deviceNames().contains(name),
                  Self.absent(base.appending(component: name + ".ini")),
                  Self.absent(base.appending(component: name + ".avd")) else {
                throw HarborError("Не удалось подтвердить удаление AVD. Проверьте Android Studio и обновите список.")
            }
        case .sdk(let id):
            try sdk.uninstall(item, id: id, willDelete: willDelete)
        case .image(let id):
            guard item.blockedReason == nil,
                  let current = try docker(summary: false).items.first(where: { $0.operation == item.operation }) else {
                throw HarborError("Образ недоступен. Проверьте список Docker.")
            }
            if let reason = current.blockedReason {
                throw HarborError("Удаление заблокировано. \(reason).")
            }
            guard current.title == item.title else {
                throw HarborError("Изменились теги образа. Проверьте список Docker.")
            }
            try willDelete()
            _ = try cli.run(.docker, ["image", "rm", "--no-prune", id])
            guard try !listedImages().contains(where: { $0.ID == id }) else {
                throw HarborError("Docker не подтвердил удаление образа. Обновите список.")
            }
        case .trash:
            throw HarborError("Ожидался ресурс инструмента.")
        }
    }
}
