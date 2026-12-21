import Foundation

/// Only explicitly batched, user-managed files. Applications and services have a separate restore order.
package struct FileRestore: Identifiable, Sendable {
    package let id: UUID
    package let records: [Receipt]
    private let trash: Trash

    package init?(_ operation: HistoryOperation, home: URL = .homeDirectory) {
        guard !operation.estimated, operation.records.allSatisfy({
            !$0.isLaunchItem && $0.original?.pathExtension.lowercased() != "app" && $0.batchID == operation.id
        }) else { return nil }
        id = operation.id
        trash = Trash(home: home)
        records = operation.records.filter { !$0.restored && $0.trashed != nil && $0.identity != nil }
        guard !records.isEmpty else { return nil }
    }

    package func perform(_ selection: Set<UUID>, journal: Journal) throws {
        var history = try journal.loadForRestore()
        let chosen = records.filter { selection.contains($0.id) }
        let indices = history.indices.filter { selection.contains(history[$0].id) }
        let preview = Dictionary(chosen.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard !selection.isEmpty, indices.count == selection.count, chosen.count == selection.count,
              preview.count == selection.count, Set(indices.map { history[$0].id }) == selection,
              Set(chosen.compactMap { $0.original?.path.lowercased() }).count == selection.count,
              Set(chosen.compactMap(\.identity)).count == selection.count,
              indices.allSatisfy({ preview[history[$0].id] == history[$0] }) else {
            throw HarborError("Состав операции изменился. Обновите историю.")
        }
        try journal.prepare()
        for index in indices {
            let item = history[index]
            do {
                let (source, _) = try trash.restorePaths(item)
                var info = stat()
                guard lstat(source.path, &info) == 0, info.st_uid == getuid() else {
                    throw HarborError("Проверьте права в Finder.")
                }
            } catch { throw HarborError("\(item.title) • \(error.localizedDescription)") }
        }
        for index in indices {
            try trash.restore(history[index])
            guard history[index].isBackInPlace else { throw HarborError("Проверьте объект в Finder.") }
            history[index].restored = true
        }
        try journal.save(history)
    }
}
