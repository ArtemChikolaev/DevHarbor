import Foundation

package struct RuntimeTarget: Equatable, Sendable {
    package let image: UUID
    package let profile: String
    package let build: String
    package let deviceIDs: Set<String>
}

package struct RuntimeReport: Sendable {
    package struct Group: Identifiable, Sendable {
        package var id: String { identifier + ":" + build }
        package let identifier: String
        package let name: String
        package let build: String
        package let bytes: Int64?
        package let status: String
        package let devices: [Candidate]
        package let removal: Candidate?
    }

    let registeredIDs: Set<UUID>?
    package let assets: [RuntimeAsset]
    package var assetBytes: Int64 { assets.reduce(0) { $0 + $1.bytes } }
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
        let identifier: String?
        let deletable: Bool?
        let path: String?
        let parentImagePath: String?
        let runtimeBundlePath: String?
        let runtimeIdentifier: String?
        let build: String?
        let sizeBytes: Int64?
        let state: String?
        let version: String?
    }
}

package extension Resources {
    func runtimeReport() throws -> RuntimeReport {
        let select = Process()
        select.executableURL = URL(filePath: "/usr/bin/xcode-select")
        select.arguments = ["-p"]
        let developer = (try? LocalCommands.output(select)).map {
            String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var notes: [String] = []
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
            images = try runtimeImages()
        } catch {
            try Task.checkCancellation()
            notes.append("Размеры сред недоступны • " + error.localizedDescription)
        }
        // Read device state last. simctl would otherwise shut down a booted device on delete.
        let devices = try simulators(includingActive: true)
        notes += devices.notes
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
            let parts = (id.components(separatedBy: ".").last ?? id).split(separator: "-")
            let fallback = [String(parts.first ?? ""), parts.dropFirst().joined(separator: ".")]
                .filter { !$0.isEmpty }.joined(separator: " ")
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
                let devices = selected == build ? linked : []
                var removal: Candidate?
                if let image, let uuid = image.identifier.flatMap(UUID.init(uuidString:)),
                   images.filter({ $0.identifier?.uppercased() == uuid.uuidString }).count == 1,
                   !id.isEmpty, !build.isEmpty, matching.count == 1, disks.count == 1,
                   profile?.isAvailable == true, image.deletable == true, image.state == "Ready",
                   let size = image.sizeBytes, size > 0, notes.isEmpty {
                    let target = RuntimeTarget(image: uuid, profile: id, build: build, deviceIDs: Set(devices.map(\.id)))
                    let paths = [image.path, image.parentImagePath, image.runtimeBundlePath]
                        .compactMap { $0 }.map { URL(filePath: $0) } + devices.flatMap(\.managedPaths)
                    let blocked = devices.contains { $0.blockedReason != nil || $0.missingRuntime }
                    let reason = devices.contains { $0.blockedReason == "Запущен" } ?
                        "Остановите симулятор" : "Проверьте устройства"
                    removal = Candidate(title: name, subtitle: "Сборка " + build, icon: "shippingbox.fill",
                                        bytes: size, risk: .permanent, operation: .runtime(target),
                                        managedPaths: paths.sorted { $0.path < $1.path },
                                        blockedReason: blocked ? reason : nil)
                }
                groups.append(.init(identifier: id, name: name, build: build,
                                    bytes: image?.sizeBytes, status: status, devices: devices, removal: removal))
            }
            if selected == nil && !linked.isEmpty {
                groups.append(.init(identifier: id, name: fallback, build: "—", bytes: nil,
                                    status: builds.isEmpty ? "Среда не найдена" : "Сборка не определена", devices: linked, removal: nil))
            }
        }
        let registered = notes.isEmpty ? Self.validImageIDs(images) : nil
        var assets: [RuntimeAsset] = []
        if registered != nil {
            let installed = Set(profiles.map(\.buildversion) + images.compactMap(\.build))
            do { assets = try RuntimeAsset.scan(root: assetRoot, installed: installed) }
            catch {
                try Task.checkCancellation()
                notes.append("Не удалось проверить системные образы • " + error.localizedDescription)
            }
        }
        return RuntimeReport(registeredIDs: registered, assets: assets, developer: developer, groups: groups.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedDescending
        }, notes: notes)
    }
}

extension Resources {
    private func runtimeImages() throws -> [RuntimeReport.Image] {
        let data = try cli.run(.simulator, ["runtime", "list", "-j"])
        let images = try JSONDecoder().decode([String: RuntimeReport.Image].self, from: data)
        guard images.allSatisfy({ key, image in
            guard let identifier = image.identifier else { return true }
            return key.uppercased() == identifier.uppercased()
        }) else { throw HarborError("Идентификаторы образов Xcode не совпадают.") }
        return Array(images.values)
    }

    func requestRuntimeDeletion(_ item: Candidate, willDelete: () throws -> Void) throws {
        let report = try runtimeReport()
        guard case .runtime(let target) = item.operation, item.blockedReason == nil,
              report.registeredIDs?.contains(target.image) == true,
              let current = report.groups.compactMap(\.removal).first(where: { $0.operation == item.operation }),
              current.blockedReason == nil, current.title == item.title, current.bytes == item.bytes,
              current.managedPaths == item.managedPaths else {
            throw HarborError("Среда или устройства изменились. Проверьте список и завершите работу симуляторов.")
        }
        try willDelete()
        _ = try cli.run(.simulator, ["runtime", "delete", target.image.uuidString])
    }

    // Only poll read-only snapshots. Never repeat the destructive request, even on timeout.
    func confirmRuntimeDeletion(_ target: RuntimeTarget) async throws {
        for delay in [.zero] + runtimeCheckDelays {
            try await Task.sleep(for: delay)
            if let images = try? runtimeImages(), let ids = Self.validImageIDs(images),
               !ids.contains(target.image), !images.contains(where: { $0.build == target.build }) {
                return
            }
        }
        try Task.checkCancellation()
        throw HarborError(CleanupReport.waitingForRuntime)
    }

    private static func validImageIDs(_ images: [RuntimeReport.Image]) -> Set<UUID>? {
        guard images.allSatisfy({ $0.build?.isEmpty == false && $0.runtimeIdentifier?.isEmpty == false }) else { return nil }
        let ids = Set(images.compactMap { $0.identifier.flatMap(UUID.init(uuidString:)) })
        return ids.count == images.count ? ids : nil
    }
}
