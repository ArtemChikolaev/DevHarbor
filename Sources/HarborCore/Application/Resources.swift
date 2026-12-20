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
        }
        let devices: [String: [Device]]
    }

    private func apple() throws -> [Candidate] {
        let data = try cli.run(.simulator, ["list", "devices", "-j"])
        let groups = try JSONDecoder().decode(Devices.self, from: data).devices
        return groups.flatMap { runtime, devices -> [Candidate] in
            let parts = (runtime.split(separator: ".").last.map(String.init) ?? runtime).split(separator: "-")
            let system = [String(parts.first ?? ""), parts.dropFirst().joined(separator: ".")].joined(separator: " ")
            return devices.filter { $0.state == "Shutdown" }.map { device in
                let state = device.isAvailable == false ? " • нет рантайма" : ""
                return Candidate(title: device.name, subtitle: system + state,
                                 icon: "iphone", bytes: device.dataPathSize,
                                 risk: .permanent, operation: .simulator(device.udid))
            }
        }
    }

    private func android(measure: Bool) throws -> Findings {
        let data = try cli.run(.android, ["list", "avd", "-c"])
        let base = home.appending(path: ".android/avd")
        var result = Findings()
        for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
            let name = String(line)
            guard name.range(of: #"^[a-zA-Z0-9_][a-zA-Z0-9_.-]*\z"#, options: .regularExpression) != nil else { continue }
            let url = base.appending(path: name + ".avd")
            let ini = base.appending(path: name + ".ini")
            guard let config = try? String(contentsOf: ini, encoding: .utf8),
                  config.split(whereSeparator: \.isNewline).filter({ $0.hasPrefix("path=") }) == ["path=" + url.path],
                  ini.resolvingSymlinksInPath().path == ini.path,
                  url.resolvingSymlinksInPath().path == url.path,
                  let files = try? FileManager.default.contentsOfDirectory(atPath: url.path) else {
                result.notes.append("\(name) • нестандартный путь AVD или нет доступа.")
                continue
            }
            if files.contains(where: { $0.hasSuffix(".lock") }) {
                result.notes.append("\(name) • есть файлы блокировки. Проверьте устройство в Android Studio.")
                continue
            }
            result.items.append(Candidate(title: name, subtitle: "Android • AVD", icon: "smartphone",
                                          bytes: measure ? try meter.size(url).bytes : nil,
                                          risk: .permanent, operation: .android(name)))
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
        do {
            let avds = try android(measure: true)
            result.items += avds.items
            result.notes += avds.notes
        } catch {
            try Task.checkCancellation()
            result.notes.append("Android • \(error.localizedDescription)")
        }
        result.items.sort { ($0.bytes ?? 0) > ($1.bytes ?? 0) }
        return result
    }

    private struct Image: Decodable {
        let ID: String
        let Repository: String
        let Tag: String
        let Size: String
    }

    package func docker() throws -> Findings {
        let data = try cli.run(.docker, ["image", "ls", "--no-trunc", "--format", "{{json .}}"])
        let images = try data.split(separator: 10).map { try JSONDecoder().decode(Image.self, from: Data($0)) }
        var result = Findings()
        for (id, matching) in Dictionary(grouping: images, by: \.ID) {
            guard id.range(of: #"^sha256:[a-f0-9]{64}\z"#, options: .regularExpression) != nil,
                  let first = matching.first else { continue }
            let names = matching.map { $0.Repository == "<none>" ? "Без тега" : "\($0.Repository):\($0.Tag)" }
            result.items.append(Candidate(title: names.sorted().joined(separator: ", "),
                                          subtitle: "\(first.Size) • \(id.prefix(19))", icon: "shippingbox.fill",
                                          bytes: nil, risk: .permanent, operation: .image(id)))
        }
        result.items.sort { $0.title < $1.title }
        return result
    }

    func delete(_ item: Candidate) throws {
        switch item.operation {
        case .simulator(let uuid):
            guard try apple().contains(where: { $0.operation == item.operation }) else {
                throw HarborError("Симулятор запущен или больше не доступен.")
            }
            _ = try cli.run(.simulator, ["delete", uuid.uuidString])
        case .android(let name):
            guard try android(measure: false).items.contains(where: { $0.operation == item.operation }) else {
                throw HarborError("AVD запущен или больше не доступен.")
            }
            _ = try cli.run(.android, ["delete", "avd", "-n", name])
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
