import Foundation

package struct Outcome: Sendable {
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
                         systemMove: (@Sendable (URL, Identity) async throws -> URL)? = nil,
                         isRunning: @Sendable (Application) -> Bool = { _ in false }) async -> Outcome {
        if let app {
            guard (try? inventory.application(at: app.url)) == app else {
                return Outcome(failure: "Пакет изменился. Повторите проверку.")
            }
            if items.contains(where: { $0.id != app.id }) {
                guard let apps = try? inventory.applications(),
                      !apps.contains(where: { $0.id != app.id && $0.bundleID.lowercased() == app.bundleID.lowercased() })
                else { return Outcome(failure: "Найдена другая копия приложения. Обновите список.") }
            }
        }
        let services = items.filter { $0.risk == .service }
        if !services.isEmpty {
            guard let app, items.first?.id == app.id else {
                return Outcome(failure: "Файл автозапуска можно убрать только вместе с приложением.")
            }
            let linked = Set(Installation.services(for: app, home: .homeDirectory).map(\.path))
            guard services.allSatisfy({ linked.contains($0.id) }) else {
                return Outcome(failure: "Список служб изменился. Обновите список.")
            }
        }
        var outcome = Outcome()
        var openFiles: OpenFiles?
        for item in items {
            do {
                if let reason = item.blockedReason { throw HarborError(reason) }
                if let app, isRunning(app) { throw HarborError("Сначала закройте \(app.name).") }
                let destination: URL?
                let identity: Identity?
                if case .trash(let url, let key) = item.operation {
                    if item.junk != nil || inventory.isCache(url) {
                        if openFiles == nil || (openFiles?.created.duration(to: .now) ?? .zero) > .seconds(3) {
                            openFiles = try OpenFiles()
                        }
                        if item.junk != nil {
                            try JunkFinder().revalidate(item, open: openFiles)
                        } else if let openFiles {
                            try inventory.checkCache(item, at: url, open: openFiles)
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
                outcome.receipts.append(Receipt(id: UUID(), date: Date(), title: item.title, bytes: item.bytes,
                                                original: item.url, trashed: destination, identity: identity))
            } catch {
                outcome.failures.append("\(item.title) • \(error.localizedDescription)")
                // Keep support files intact if moving the application itself failed.
                if app != nil { break }
            }
        }
        return outcome
    }
}
