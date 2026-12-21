import Foundation

package enum SmartSource: String, CaseIterable, Sendable {
    case junk = "Файлы и кэши"
    case projects = "Проекты"
    case leftovers = "Остатки приложений"
    case tools = "Кэши инструментов"
    case caches = "Кэши и сборки"
    case archives = "Архивы Xcode"
    case support = "DeviceSupport"
    case runtimes = "Среды Xcode"
    case simulators = "Симуляторы"
    case android = "Android"
    case docker = "Docker"
}

package struct SmartCleanup: Sendable {
    let inventory: Inventory
    let resources: Resources
    let journal: Journal

    package init(inventory: Inventory, resources: Resources, journal: Journal) {
        self.inventory = inventory
        self.resources = resources
        self.journal = journal
    }

    package func scan(downloads: Bool, projects: [URL],
                      progress: @Sendable (Int, Int, String) async -> Void) async throws -> Findings {
        let finder = JunkFinder(home: inventory.home)
        let steps: [SmartSource] = [.junk, .projects, .leftovers, .tools, .caches, .runtimes, .android, .docker]
        var result = Findings()
        for (index, source) in steps.enumerated() {
            try Task.checkCancellation()
            await progress(index, steps.count, source.rawValue)
            try Task.checkCancellation()
            do {
                let found: Findings
                switch source {
                case .junk:
                    found = try finder.find(downloads: downloads, projects: [])
                    result.dockerDiskBytes = found.dockerDiskBytes
                case .projects:
                    guard !projects.isEmpty else { continue }
                    found = try finder.find(downloads: false, projects: projects, projectsOnly: true)
                case .leftovers:
                    found = try inventory.leftovers(journal.loadForRestore())
                case .tools: found = try inventory.tools()
                case .caches: found = try inventory.caches(skipping: Set(result.items.map(\.id)))
                case .runtimes:
                    let report = try resources.runtimeReport()
                    var runtime = Findings()
                    runtime.notes = report.notes
                    for group in report.groups {
                        if let image = group.removal { runtime.items.append(image) }
                        else if group.build != "—" {
                            runtime.notes.append(group.name + " • " + group.status + " • проверьте в Xcode")
                        }
                        runtime.items += group.devices
                    }
                    found = runtime
                case .android: found = try resources.android()
                case .docker:
                    found = try resources.docker()
                    result.buildCacheSize = found.buildCacheSize
                case .archives, .support, .simulators: continue
                }
                result.items += found.items.map { value in
                    var item = value
                    if case .simulator = value.operation { item.smartSource = .simulators }
                    else if value.xcodeKind == .archive { item.smartSource = .archives }
                    else if value.xcodeKind == .support { item.smartSource = .support }
                    else { item.smartSource = source }
                    return item
                }
                result.notes += found.notes.map { source.rawValue + " • " + $0 }
            } catch {
                try Task.checkCancellation()
                result.notes.append(source.rawValue + " • " + error.localizedDescription)
            }
        }
        try Task.checkCancellation()
        result.items = Self.unique(result.items)
        return result
    }

    // Prefer a verified owner over a generic cache. Prefer specific children over a broad parent.
    static func unique(_ input: [Candidate]) -> [Candidate] {
        var byID: [String: Candidate] = [:]
        var parents = Set<String>()
        for item in input {
            if let previous = byID[item.id] {
                var kept = item.leftoverID != nil ? item : previous
                let other = item.leftoverID != nil ? previous : item
                // The generic cache scan does not know about uninstalls. Only supersede
                // its updater rule for the same snapshot, never a busy or changed file.
                if kept.leftoverID != nil, other.junk == .caches, other.blockedReason == CachePolicy.updateBlock {
                    if kept.revision != other.revision { kept.blockedReason = "Объект изменился" }
                } else {
                    kept.blockedReason = previous.blockedReason ?? item.blockedReason
                }
                kept.mergedCategories = previous.mergedCategories.union(item.mergedCategories)
                for entry in [previous, item] {
                    if let category = entry.junk?.rawValue ?? entry.cacheGroup { kept.mergedCategories.insert(category) }
                    if let source = entry.smartSource { kept.mergedCategories.insert(source.rawValue) }
                }
                if previous.operation != item.operation { kept.blockedReason = "Объект изменился" }
                byID[item.id] = kept
            } else { byID[item.id] = item }
            if item.url != nil {
                var path = item.id[...]
                while let slash = path.lastIndex(of: "/") {
                    path = path[..<slash]
                    if !parents.insert(String(path)).inserted { break }
                }
            }
        }
        var seen = Set<Identity>()
        let unique = byID.values.sorted { a, b in
            if (a.leftoverID != nil) != (b.leftoverID != nil) { return a.leftoverID != nil }
            return a.id < b.id
        }.filter { item in
            guard case .trash(_, let key) = item.operation else { return true }
            return !parents.contains(item.id) && seen.insert(key).inserted
        }
        return unique.sorted {
            if $0.bytes != $1.bytes { return ($0.bytes ?? -1) > ($1.bytes ?? -1) }
            return $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
    }
}
