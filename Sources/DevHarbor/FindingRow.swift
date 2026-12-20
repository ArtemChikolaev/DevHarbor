import HarborCore

// Flatten before layout so expanding a group never changes the number of views per list element.
enum FindingRow: Identifiable {
    case smart(String, [Candidate])
    case junk(JunkKind, [Candidate])
    case tool(CacheSection)
    case cache(CacheSection)
    case item(Candidate, nested: Bool)

    var id: String {
        switch self {
        case .smart(let title, _): "smart:" + title
        case .junk(let kind, _): "junk:" + kind.rawValue
        case .tool(let group): "tool:" + group.id
        case .cache(let group): "cache:" + group.id
        case .item(let item, _): "item:" + item.id
        }
    }

    static func rows(for items: [Candidate], page: Page, expanded: Set<JunkKind>,
                     cacheGroups: Set<String>, foldedTools: Set<String>) -> [Self] {
        var rows: [Self] = []
        if [.junk, .projects, .leftovers].contains(page) {
            let extra = items.filter { page != .junk || $0.junk == nil || $0.junk == .projects }
            let groups = Dictionary(grouping: extra) { item -> String in
                if item.junk == .projects, let url = item.url {
                    return "Проект • " + url.deletingLastPathComponent().shortPath
                }
                if let owner = item.leftoverID { return "Остатки • " + owner }
                return item.smartSource?.rawValue ?? "Другие файлы"
            }
            for title in groups.keys.sorted() {
                guard let members = groups[title] else { continue }
                rows.append(.smart(title, members))
                if cacheGroups.contains(title) {
                    rows += members.map { .item($0, nested: true) }
                }
            }
            if page != .junk { return rows }
        }
        switch page {
        case .junk:
            let groups = Dictionary(grouping: items.filter { $0.junk != .projects }, by: \.junk)
            let kinds = groups.keys.compactMap { $0 }.sorted { lhs, rhs in
                let a = groups[lhs]?.total ?? 0
                let b = groups[rhs]?.total ?? 0
                return a == b ? lhs.rawValue < rhs.rawValue : a > b
            }
            for kind in kinds {
                guard let members = groups[kind] else { continue }
                rows.append(.junk(kind, members))
                if expanded.contains(kind) {
                    rows.append(contentsOf: members.map { .item($0, nested: true) })
                }
            }
        case .tools, .android, .caches, .xcode, .flutter:
            for group in CacheSection.sections(items) {
                if page == .xcode && group.first.xcodeKind != nil {
                    rows.append(contentsOf: group.items.map { .item($0, nested: false) })
                    continue
                }
                if page.isTool || page == .android {
                    rows.append(.tool(group))
                    if foldedTools.contains(group.id) { continue }
                } else if group.first.cacheGroup != nil {
                    rows.append(.cache(group))
                    if !cacheGroups.contains(group.id) { continue }
                } else {
                    rows.append(.item(group.first, nested: false))
                    continue
                }
                rows.append(contentsOf: group.items.map { .item($0, nested: true) })
            }
        default:
            return items.map { .item($0, nested: false) }
        }
        return rows
    }
}
