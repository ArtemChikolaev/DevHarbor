import Foundation

package struct RuntimeReport: Sendable {
    package struct Group: Identifiable, Sendable {
        package var id: String { identifier + ":" + build }
        package let identifier: String
        package let name: String
        package let build: String
        package let bytes: Int64?
        package let status: String
        package let devices: [Candidate]
    }

    package let developer: String?
    package let groups: [Group]
    package let notes: [String]
    package var bytes: Int64 { groups.reduce(0) { $0 + ($1.bytes ?? 0) } }

    struct Profile: Decodable {
        let identifier: String
        let name: String
        let buildversion: String
        let isAvailable: Bool
    }
    struct Profiles: Decodable { let runtimes: [Profile] }
    struct Image: Decodable {
        let runtimeIdentifier: String?
        let build: String?
        let sizeBytes: Int64?
        let state: String?
        let version: String?
    }
}

package extension Resources {
    func runtimeReport() throws -> RuntimeReport {
        let devices = try simulators(includingActive: true)
        var notes = devices.notes
        var profiles: [RuntimeReport.Profile] = []
        var images: [RuntimeReport.Image] = []
        do {
            let data = try cli.run(.simulator, ["list", "runtimes", "-j"])
            profiles = try JSONDecoder().decode(RuntimeReport.Profiles.self, from: data).runtimes
        } catch {
            try Task.checkCancellation()
            notes.append("Профили Xcode • " + error.localizedDescription)
        }
        do {
            let data = try cli.run(.simulator, ["runtime", "list", "-j"])
            images = Array(try JSONDecoder().decode([String: RuntimeReport.Image].self, from: data).values)
        } catch {
            try Task.checkCancellation()
            notes.append("Размеры сред недоступны • " + error.localizedDescription)
        }
        let index = Dictionary(grouping: devices.items) { $0.runtimeID ?? "" }
        var groups: [RuntimeReport.Group] = []
        let ids = Set(profiles.map(\.identifier) + images.compactMap(\.runtimeIdentifier)).union(index.keys)
        for id in ids {
            let matching = profiles.filter { $0.identifier == id }
            let disks = images.filter { $0.runtimeIdentifier == id }
            let builds = Set(matching.map(\.buildversion) + disks.compactMap(\.build))
            let active = matching.filter(\.isAvailable)
            let selected = active.count == 1 ? active[0].buildversion : (builds.count == 1 ? builds.first : nil)
            let linked = index[id] ?? []
            let fallback = (id.components(separatedBy: ".").last ?? id).replacingOccurrences(of: "-", with: " ")
            for build in builds {
                let profile = matching.first { $0.buildversion == build }
                let exact = disks.filter { $0.build == build }
                let image = exact.count == 1 ? exact.first : nil
                let status = profile?.isAvailable == false ? "Недоступна" :
                    (image?.state == "Ready" ? "Готова" : image?.state ?? "Нет данных об образе")
                var name = profile?.name ?? fallback
                if let version = image?.version, let platform = name.split(separator: " ").first {
                    name = "\(platform) \(version)"
                }
                groups.append(.init(identifier: id, name: name, build: build,
                                    bytes: image?.sizeBytes, status: status, devices: selected == build ? linked : []))
            }
            if selected == nil && !linked.isEmpty {
                groups.append(.init(identifier: id, name: fallback, build: "—", bytes: nil,
                                    status: builds.isEmpty ? "Среда не найдена" : "Сборка не определена", devices: linked))
            }
        }
        let select = Process()
        select.executableURL = URL(filePath: "/usr/bin/xcode-select")
        select.arguments = ["-p"]
        let developer = (try? LocalCommands.output(select)).map {
            String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return RuntimeReport(developer: developer, groups: groups.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedDescending
        }, notes: notes)
    }
}
