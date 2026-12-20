import Foundation

package struct Outcome: Sendable {
    package var restoreStates: [UUID: Receipt.RestoreState] = [:]
    package var completedIDs = Set<String>()
    package var receipts: [Receipt] = []
    package var failures: [String] = []

    package init(failure: String? = nil) {
        if let failure { failures = [failure] }
    }
}

package struct Cleanup: Sendable {
    private let trash: any Recycling
    private let resources: Resources
    private let inventory: Inventory

    package init(trash: any Recycling = Trash(), resources: Resources = Resources(),
                 inventory: Inventory = Inventory()) {
        self.inventory = inventory
        self.trash = trash
        self.resources = resources
    }

    package func perform(_ items: [Candidate], app: Application? = nil,
                         batchTitle: String = "Перенос в Корзину",
                         shouldProceed: @Sendable (Int) async -> Bool = { _ in true },
                         record: (@Sendable (Receipt) throws -> Void)? = nil,
                         systemMove: (@Sendable (URL, Identity) async throws -> URL)? = nil,
                         isRunning: @Sendable (Application) -> Bool = { _ in false }) async -> Outcome {
        if let app, let failure = preflight(items, app: app) { return Outcome(failure: failure) }
        let batchID = UUID()
        var outcome = Outcome()
        var openFiles: OpenFiles?
        for (index, item) in items.enumerated() {
            if !(await shouldProceed(index)) { break }
            do {
                if let reason = item.blockedReason { throw HarborError(reason) }
                if let app, isRunning(app) { throw HarborError("Сначала закройте \(app.name).") }
                let destination: URL?
                let identity: Identity?
                if case .trash(let url, let key) = item.operation {
                    if item.id == app?.id {
                        let scan = try DiskScanner().size(url)
                        guard scan.skipped == 0, !scan.containsDockerDisk, scan.bytes == item.bytes else {
                            throw HarborError("Содержимое приложения изменилось или защищено. Обновите список.")
                        }
                    } else if item.risk == .service {
                        guard let app, Installation.linked(url, to: app) else {
                            throw HarborError("Путь к службе изменился.")
                        }
                    } else if item.junk != nil || inventory.isCache(url) || (app != nil && item.id != app?.id) {
                        if openFiles == nil || (openFiles?.created.duration(to: .now) ?? .zero) > .seconds(3) {
                            openFiles = try OpenFiles()
                        }
                        if item.junk != nil {
                            try inventory.revalidateJunk(item, open: openFiles)
                        } else if let openFiles {
                            try inventory.checkContents(item, at: url, open: openFiles)
                        }
                    }
                    if let systemMove, item.id == app?.id || item.risk == .service {
                        destination = try await systemMove(url, key)
                    } else {
                        destination = try trash.move(url, expected: key)
                    }
                    identity = key
                } else {
                    try resources.delete(item)
                    destination = nil
                    identity = nil
                }
                let receipt = Receipt(id: UUID(), date: Date(), title: item.title, bytes: item.bytes,
                                      original: item.url, trashed: destination, identity: identity,
                                      batchID: batchID, batchTitle: batchTitle)
                outcome.completedIDs.insert(item.id)
                outcome.receipts.append(receipt)
                if destination != nil { outcome.restoreStates[receipt.id] = receipt.restoreState }
                do { try record?(receipt) }
                catch {
                    outcome.failures.append("Операция выполнена, но запись истории прервана. \(error.localizedDescription)")
                    break
                }
            } catch {
                outcome.failures.append("\(item.title) • \(error.localizedDescription)")
                // Keep support files intact if moving the application itself failed.
                if app != nil { break }
            }
        }
        return outcome
    }

    private func preflight(_ items: [Candidate], app: Application) -> String? {
        guard (try? inventory.application(at: app.url)) == app else {
            return "Пакет изменился. Повторите проверку."
        }
        let related = items.filter { $0.id != app.id }
        guard !related.isEmpty else { return nil }
        // If a related item fails this check, leave the entire selection intact.
        do {
            if let reason = try inventory.sharedDataBlock(app) { return reason }
            let open = try OpenFiles()
            for item in related {
                guard let url = item.url, item.blockedReason == nil else { return "\(item.title) недоступен." }
                if item.risk == .service {
                    guard items.first?.id == app.id else {
                        return "Файл автозапуска можно убрать только вместе с приложением."
                    }
                    guard case .trash(_, let key) = item.operation, try trash.identity(url) == key,
                          inventory.linkedServices(app).contains(where: { $0.path == url.path }) else {
                        return "Список служб изменился. Обновите список."
                    }
                } else {
                    try inventory.checkContents(item, at: url, open: open)
                }
            }
        } catch { return error.localizedDescription }
        return nil
    }
}
