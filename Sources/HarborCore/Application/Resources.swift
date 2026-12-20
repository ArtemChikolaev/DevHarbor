import Foundation

package struct Resources: Sendable {
    private let cli: any CommandRunning
    private let home: URL
    private let meter: any Measuring

    package init(cli: any CommandRunning = LocalCommands(), home: URL = .homeDirectory,
                 meter: any Measuring = DiskScanner()) {
        self.cli = cli
        self.home = home
        self.meter = meter
    }

    private struct Devices: Decodable {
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

    private func apple(matching id: UUID? = nil) throws -> [Candidate] {
        let data = try cli.run(.simulator, ["list", "devices", "-j"])
        let groups = try JSONDecoder().decode(Devices.self, from: data).devices
        return groups.flatMap { runtime, devices -> [Candidate] in
            let parts = (runtime.split(separator: ".").last.map(String.init) ?? runtime).split(separator: "-")
            let system = [String(parts.first ?? ""), parts.dropFirst().joined(separator: ".")].joined(separator: " ")
            return devices.filter { $0.state == "Shutdown" && (id == nil || id == $0.udid) }.map { device in
                let missing = device.isAvailable == false &&
                    device.availabilityError?.localizedCaseInsensitiveContains("runtime profile not found") == true
                let state = missing ? " • нет рантайма" : (device.isAvailable == false ? " • недоступен" : "")
                let folder = home.appending(path: "Library/Developer/CoreSimulator/Devices/\(device.udid.uuidString)/data")
                let activity = device.lastBootedAt.flatMap(Self.timestamp).map { Activity($0, source: .launch) }
                    ?? Self.modified(folder).map { Activity($0, source: .bootUnknown) }
                return Candidate(title: device.name, subtitle: system + state,
                                 icon: "iphone", bytes: device.dataPathSize,
                                 risk: .permanent, operation: .simulator(device.udid),
                                 activity: activity, missingRuntime: missing,
                                 blockedReason: device.isAvailable == false && !missing ? "Нет доступа" : nil)
            }
        }
    }

    private static func modified(_ url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    private static func timestamp(_ text: String) -> Date? {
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
        let paths = config.split(whereSeparator: \.isNewline).filter { $0.hasPrefix("path=") }
        return paths == ["path=" + folder.path]
    }

    private func devices(measure: Bool) throws -> Findings {
        let data = try cli.run(.android, ["list", "avd", "-c"])
        let base = home.appending(path: ".android/avd")
        var result = Findings()
        for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
            let name = String(line)
            guard Self.validAVDName(name) else { continue }
            let url = base.appending(path: name + ".avd")
            let ini = base.appending(path: name + ".ini")
            guard let configKey = try? Trash().identity(ini), Self.standardPath(ini, url),
                  let deviceKey = try? Trash().identity(url),
                  let files = try? FileManager.default.contentsOfDirectory(atPath: url.path) else {
                result.notes.append("\(name) • нестандартный путь AVD или нет доступа.")
                continue
            }
            let locked = files.contains(where: { $0.hasSuffix(".lock") })
            if locked && !measure { continue }
            if locked {
                result.notes.append("\(name) • есть файлы блокировки. Проверьте устройство в Android Studio.")
            }
            let boot = Self.modified(url.appending(path: "bootcompleted.ini"))
            let activity = boot.map { Activity($0, source: .launch) }
                ?? Self.modified(url).map { Activity($0, source: .modified) }
            let scan = measure ? try meter.measure(url, details: true, progress: { _ in }) : nil
            let image = (try? AndroidSDK.imagePaths(in: url).first)?.split(separator: "/").suffix(3).joined(separator: "/")
            let data = scan?.children.filter { $0.url.lastPathComponent.hasPrefix("userdata") }
                .reduce(Int64(0)) { $0 + $1.bytes }
            result.items.append(Candidate(title: name.replacingOccurrences(of: "_", with: " "),
                                          subtitle: image ?? "Android • AVD", icon: "smartphone", bytes: scan?.bytes,
                                          risk: .permanent, operation: .android(name), activity: activity,
                                          cacheGroup: "Виртуальные устройства", deviceFiles: [deviceKey, configKey],
                                          blockedReason: locked ? "Блокировка AVD" : nil,
                                          snapshotBytes: scan?.children.first { $0.url.lastPathComponent == "snapshots" }?.bytes,
                                          dataBytes: data))
        }
        return result
    }

    package func simulators() throws -> Findings {
        var result = Findings()
        do { result.items = try apple() }
        catch {
            try Task.checkCancellation()
            result.notes.append("Xcode • \(error.localizedDescription)")
        }
        result.items.sort { ($0.bytes ?? 0) > ($1.bytes ?? 0) }
        return result
    }

    private var sdk: AndroidSDK { AndroidSDK(home: home, cli: cli, meter: meter) }

    package func android() throws -> Findings {
        var result = Findings()
        do { result = try devices(measure: true) }
        catch {
            try Task.checkCancellation()
            result.notes.append("AVD • \(error.localizedDescription)")
        }
        do {
            let packages = try sdk.packages()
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

    package func docker() throws -> Findings {
        let data = try cli.run(.docker, ["image", "ls", "--no-trunc", "--format", "{{json .}}"])
        let images = try data.split(separator: 10).map { try JSONDecoder().decode(Image.self, from: Data($0)) }
        var result = Findings()
        let timestamp = DateFormatter()
        timestamp.locale = Locale(identifier: "en_US_POSIX")
        timestamp.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        for (id, matching) in Dictionary(grouping: images, by: \.ID) {
            guard id.range(of: #"^sha256:[a-f0-9]{64}\z"#, options: .regularExpression) != nil,
                  let first = matching.first else { continue }
            let names = matching.map { $0.Repository == "<none>" ? "Без тега" : "\($0.Repository):\($0.Tag)" }
            let created = first.CreatedAt.flatMap { timestamp.date(from: String($0.prefix(25))) }
            result.items.append(Candidate(title: names.sorted().joined(separator: ", "),
                                          subtitle: "\(first.Size) • \(id.prefix(19))", icon: "shippingbox.fill",
                                          bytes: nil, risk: .permanent, operation: .image(id),
                                          activity: created.map { Activity($0, source: .created) }))
        }
        result.items.sort { $0.title < $1.title }
        return result
    }

    func delete(_ item: Candidate) throws {
        switch item.operation {
        case .simulator(let uuid):
            guard try apple(matching: uuid).contains(where: {
                $0.operation == item.operation && $0.activity == item.activity && $0.blockedReason == nil &&
                    $0.missingRuntime == item.missingRuntime && $0.title == item.title && $0.bytes == item.bytes
            }) else {
                throw HarborError("Симулятор запущен или больше не доступен.")
            }
            _ = try cli.run(.simulator, ["delete", uuid.uuidString])
        case .android(let name):
            guard try devices(measure: false).items.contains(where: {
                $0.operation == item.operation && $0.activity == item.activity && $0.deviceFiles == item.deviceFiles
            }) else {
                throw HarborError("AVD запущен или больше не доступен.")
            }
            _ = try cli.run(.android, ["delete", "avd", "-n", name])
        case .sdk(let id):
            try sdk.uninstall(item, id: id)
        case .image(let id):
            guard try docker().items.contains(where: { $0.operation == item.operation && $0.title == item.title }) else {
                throw HarborError("Список образов изменился.")
            }
            _ = try cli.run(.docker, ["image", "rm", "--no-prune", id])
        case .trash:
            throw HarborError("Ожидался ресурс инструмента.")
        }
    }
}
