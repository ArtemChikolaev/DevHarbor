import Foundation

package struct Outcome: Sendable {
    package var restoreStates: [UUID: Receipt.RestoreState] = [:]
    package var completedIDs = Set<String>()
    package var receipts: [Receipt] = []
    var errors: [String: String] = [:]
    var uncertain = Set<String>()
    var stopped = false
    package var failures: [String] = []

    package init(failure: String? = nil) {
        if let failure { failures = [failure] }
    }
}

package struct Cleanup: Sendable {
    private let trash: any Recycling
    private let resources: Resources
    private let inventory: Inventory
    private let journal: Journal?

    package init(trash: any Recycling = Trash(), resources: Resources = Resources(),
                 inventory: Inventory = Inventory(), journal: Journal? = nil) {
        self.journal = journal
        self.inventory = inventory
        self.trash = trash
        self.resources = resources
    }

    package func perform(_ items: [Candidate], app: Application? = nil,
                         batchID: UUID = UUID(),
                         exclusions: ExclusionPolicy = ExclusionPolicy([]),
                         batchTitle: String = "Перенос в Корзину",
                         shouldProceed: @Sendable (Int) async -> Bool = { _ in true },
                         record: (@Sendable (Receipt) throws -> Void)? = nil,
                         systemMove: (@Sendable (URL, Identity) async throws -> URL)? = nil,
                         isRunning: @Sendable (Application) -> Bool = { _ in false }) async -> Outcome {
        guard !items.contains(where: { $0.smartSource != nil && $0.url == nil }) else {
            return Outcome(failure: "Подтвердите удаление ресурса в соответствующем разделе.")
        }
        if items.count > 1, items.contains(where: { if case .runtime = $0.operation { return true }; return false }) {
            return Outcome(failure: "Подтвердите удаление каждой среды отдельно.")
        }
        let ids = Set(items.map(\.id))
        guard ids.count == items.count, !items.contains(where: { item in
            guard let url = item.url else { return false }
            var part = url.path[...]
            while let slash = part.lastIndex(of: "/") {
                part = part[..<slash]
                if ids.contains(part.isEmpty ? "/" : String(part)) { return true }
            }
            return false
        }) else { return Outcome(failure: "В списке есть повторяющиеся или вложенные пути.") }
        guard !items.contains(where: { exclusions.excludes($0, app: app) }) else {
            return Outcome(failure: "В списке есть исключённые объекты. Обновите результаты.")
        }
        for item in items where item.includesProfile || item.profileRoot != nil {
            guard let app, !item.includesProfile || (items.first?.id == app.id &&
                    item.id == inventory.home.appending(path: "Library/Caches/\(app.bundleID)").path) else {
                return Outcome(failure: "Весь профиль можно убрать только вместе с его приложением.")
            }
        }
        if let app, let failure = preflight(items, app: app) { return failure }
        var outcome = Outcome()
        var openFiles: OpenFiles?
        for (index, item) in items.enumerated() {
            if !(await shouldProceed(index)) { outcome.stopped = true; break }
            var attempted = false
            var rulesChanged = false
            // CLI queries and filesystem validation may take seconds. Check the
            // saved preview again at the last point before each side effect.
            func willChange() throws {
                if let journal, (try? journal.exclusions()) != exclusions.rules {
                    rulesChanged = true
                    throw HarborError("Изменились или недоступны исключения. Проверьте выбор.")
                }
                attempted = true
            }
            do {
                if let reason = item.blockedReason { throw HarborError(reason) }
                if let app, isRunning(app) { throw HarborError("Сначала закройте \(app.name).") }
                let destination: URL?
                let identity: Identity?
                if case .trash(let url, let key) = item.operation {
                    if let owner = item.leftoverID {
                        guard let journal else { throw HarborError("История удалений недоступна.") }
                        try inventory.verifyLeftover(item, owner: owner, history: journal.loadForRestore())
                    } else if item.id == app?.id {
                        let scan = try DiskScanner().size(url)
                        guard scan.skipped == 0, !scan.containsDockerDisk, scan.bytes == item.bytes,
                              scan.revision == item.revision else {
                            throw HarborError("Содержимое приложения изменилось или защищено. Обновите список.")
                        }
                    } else if item.risk == .service {
                        guard let app, Installation.linked(url, to: app, home: inventory.home),
                              try DiskScanner().size(url).revision == item.revision else {
                            throw HarborError("Служба изменилась. Обновите список.")
                        }
                    } else if item.junk != nil || inventory.isCache(url) || (app != nil && item.id != app?.id) {
                        if openFiles == nil || (openFiles?.created.duration(to: .now) ?? .zero) > .seconds(3) {
                            openFiles = try OpenFiles(forUninstall: app != nil)
                        }
                        if item.junk != nil {
                            try inventory.revalidateJunk(item, open: openFiles)
                        } else if let openFiles {
                            try inventory.checkContents(item, at: url, open: openFiles, uninstall: app != nil)
                        }
                    }
                    // A large bundle can take seconds to remeasure after the first check.
                    if let app, isRunning(app) { throw HarborError("Сначала закройте \(app.name).") }
                    try willChange()
                    if let systemMove, item.id == app?.id || item.risk == .service ||
                        managedData(url, owner: item.leftoverID ?? app?.bundleID) {
                        destination = try await systemMove(url, key)
                    } else {
                        destination = try trash.move(url, expected: key)
                    }
                    identity = key
                } else {
                    try resources.delete(item, willDelete: willChange)
                    if case .runtime(let target) = item.operation {
                        try await resources.confirmRuntimeDeletion(target)
                    }
                    destination = nil
                    identity = nil
                }
                let receipt = Receipt(id: UUID(), date: Date(), title: item.title, bytes: item.bytes,
                                      original: item.url, trashed: destination, identity: identity,
                                      batchID: batchID, bundleID: item.id == app?.id ? app?.bundleID : nil, batchTitle: batchTitle)
                outcome.completedIDs.insert(item.id)
                outcome.receipts.append(receipt)
                if destination != nil { outcome.restoreStates[receipt.id] = receipt.restoreState }
                do { try record?(receipt) }
                catch {
                    outcome.failures.append("Операция выполнена, но запись истории прервана. \(error.localizedDescription)")
                    break
                }
            } catch {
                if attempted, case .trash(let source, let expected) = item.operation,
                   MoveRefusal.classify(error) != nil, (try? trash.identity(source)) == expected {
                    // A confirmed refusal is safe to roll back. Never repeat the move.
                    attempted = false
                }
                outcome.errors[item.id] = error.localizedDescription
                if attempted { outcome.uncertain.insert(item.id) }
                outcome.failures.append("\(item.title) • \(error.localizedDescription)")
                // Keep support files intact if moving the application itself failed.
                if let app {
                    if !attempted, !isRunning(app), outcome.receipts.first?.original?.path == app.id,
                       !outcome.receipts.contains(where: \.isLaunchItem) {
                        undoValidatedMoves(&outcome, record: record)
                    }
                    break
                }
                if rulesChanged { break }
            }
        }
        return outcome
    }

    // macOS may allow reading and writing these directories while refusing
    // FileManager.trashItem. Limit Finder authorization to exact owner paths.
    private func managedData(_ url: URL, owner: String?) -> Bool {
        guard let owner, url.lastPathComponent == owner else { return false }
        let parent = url.deletingLastPathComponent().path
        return ["Library/Containers", "Library/Application Scripts"].contains {
            parent == inventory.home.appending(path: $0).path
        }
    }

    // A late validation failure can otherwise strand an app in the Trash while
    // its data remains installed. Never retry a move with an uncertain result.
    private func undoValidatedMoves(_ outcome: inout Outcome, record: (@Sendable (Receipt) throws -> Void)?) {
        while var receipt = outcome.receipts.last, let original = receipt.original {
            do {
                // restore checks both the Trash identity and the vacant original path.
                try trash.restore(receipt)
                guard receipt.isBackInPlace else { throw HarborError("Проверьте исходную папку в Finder.") }
            } catch {
                outcome.failures.append("Не удалось вернуть \(receipt.title). \(error.localizedDescription)")
                return
            }
            outcome.completedIDs.remove(original.path)
            outcome.restoreStates[receipt.id] = nil
            outcome.receipts.removeLast()
            receipt.restored = true
            receipt.registerRestoredApplication()
            do { try record?(receipt) }
            catch { outcome.failures.append("Не удалось обновить историю. \(error.localizedDescription)") }
        }
        outcome.failures.append("Перемещённые объекты возвращены на место.")
    }

    private func preflight(_ items: [Candidate], app: Application) -> Outcome? {
        guard (try? inventory.application(at: app.url)) == app else {
            return Outcome(failure: "Пакет изменился. Повторите проверку.")
        }
        let related = items.filter { $0.id != app.id }
        guard !related.isEmpty else { return nil }
        // If a related item fails this check, leave the entire selection intact.
        let open: OpenFiles
        do {
            if let reason = try inventory.sharedDataBlock(app) { return Outcome(failure: reason) }
            open = try OpenFiles(forUninstall: true)
        } catch { return Outcome(failure: error.localizedDescription) }
        for item in related {
            do {
                if let reason = item.blockedReason { throw HarborError(reason) }
                guard let url = item.url else { throw HarborError("Путь недоступен.") }
                if item.risk == .service {
                    guard items.first?.id == app.id else {
                        throw HarborError("Файл автозапуска можно убрать только вместе с приложением.")
                    }
                    guard case .trash(_, let key) = item.operation, try trash.identity(url) == key,
                          try DiskScanner().size(url).revision == item.revision,
                          inventory.linkedServices(app).contains(where: { $0.path == url.path }) else {
                        throw HarborError("Список служб изменился. Обновите список.")
                    }
                } else {
                    try inventory.checkContents(item, at: url, open: open, uninstall: true)
                }
            } catch {
                var failure = Outcome(failure: "\(item.title) • \(error.localizedDescription)")
                failure.errors[item.id] = error.localizedDescription
                return failure
            }
        }
        return nil
    }
}
