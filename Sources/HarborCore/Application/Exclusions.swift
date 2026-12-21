import Foundation

/// Scanning the data volume exposes the same files under a longer path.
/// Only use this spelling for comparisons, never as the target of an operation.
package func comparisonPath(_ path: String) -> String {
    let prefix = "/System/Volumes/Data"
    if path == prefix { return "/" }
    if path.hasPrefix(prefix + "/") { return String(path.dropFirst(prefix.count)) }
    return path
}

package enum Exclusion: Codable, Hashable, Sendable {
    case path(String)
    case resource(String)
    case application(bundleID: String, paths: [String])
    case category(String)

    package static func file(_ url: URL) -> Self {
        .path(url.standardizedFileURL.resolvingSymlinksInPath().path)
    }

    package static func item(_ item: Candidate) -> Self {
        item.url.map { .path($0.path) } ?? .resource(item.id)
    }

    package static func app(_ app: Application, components: [Candidate]) -> Self {
        let paths = Set(components.compactMap { $0.url?.path } + [app.id])
        return .application(bundleID: app.bundleID, paths: paths.sorted())
    }

    package var label: String {
        switch self {
        case .path(let path): path
        case .resource(let id), .category(let id): id
        case .application(let id, _): id
        }
    }

    var valid: Bool {
        guard !label.isEmpty else { return false }
        switch self {
        case .path(let path): return path.hasPrefix("/")
        case .application(_, let paths): return !paths.isEmpty && paths.allSatisfy { $0.hasPrefix("/") }
        default: return true
        }
    }
}

package struct ExclusionPolicy: Sendable {
    let rules: [Exclusion]
    private var paths = Set<String>()
    private var ancestors = Set<String>()
    private var bundles = Set<String>()
    private var resources = Set<String>()
    private var categories = Set<String>()

    package init(_ rules: [Exclusion]) {
        self.rules = rules
        for rule in rules {
            switch rule {
            case .path(let path): paths.insert(comparisonPath(path).lowercased())
            case .resource(let id): resources.insert(id)
            case .application(let id, let files):
                bundles.insert(id.lowercased())
                paths.formUnion(files.map { comparisonPath($0).lowercased() })
            case .category(let name): categories.insert(name)
            }
        }
        for path in paths {
            var parent = path[...]
            while let slash = parent.lastIndex(of: "/") {
                parent = parent[..<slash]
                ancestors.insert(parent.isEmpty ? "/" : String(parent))
            }
        }
    }

    private func matches(_ url: URL) -> Bool {
        let path = comparisonPath(url.path).lowercased()
        if paths.contains("/") || ancestors.contains(path) { return true }
        var part = path[...]
        while let slash = part.lastIndex(of: "/") {
            if paths.contains(String(part)) { return true }
            let name = String(part[part.index(after: slash)...])
            if bundles.contains(name) || (name.hasSuffix(".plist") && bundles.contains(String(name.dropLast(6)))) {
                return true
            }
            part = part[..<slash]
        }
        return false
    }

    package func excludes(_ item: Candidate, app: Application? = nil) -> Bool {
        if let owner = item.leftoverID, bundles.contains(owner.lowercased()) { return true }
        if !categories.isDisjoint(with: item.mergedCategories) { return true }
        if let source = item.smartSource, categories.contains(source.rawValue) { return true }
        if let app, bundles.contains(app.bundleID.lowercased()) { return true }
        if let group = item.junk?.rawValue ?? item.cacheGroup, categories.contains(group) { return true }
        if case .runtime(let target) = item.operation, !resources.isDisjoint(with: target.deviceIDs) { return true }
        if resources.contains(item.id) { return true }
        if paths.isEmpty && bundles.isEmpty { return false }
        return item.url.map(matches) == true || item.managedPaths.contains(where: matches)
    }
}

package extension Journal {
    private var rulesURL: URL { directory.appending(path: "exclusions.json") }

    func exclusions() throws -> [Exclusion] {
        do {
            let rules = try JSONDecoder().decode([Exclusion].self, from: Data(contentsOf: rulesURL))
            guard rules.allSatisfy(\.valid) else { throw HarborError("Повреждены правила исключений.") }
            return rules
        } catch CocoaError.fileReadNoSuchFile { return [] }
    }

    func saveExclusions(_ rules: [Exclusion], replacing previous: [Exclusion]) throws {
        guard try exclusions() == previous, rules.allSatisfy(\.valid) else {
            throw HarborError("Правила изменились. Обновите список исключений.")
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(rules).write(to: rulesURL, options: .atomic)
    }
}
