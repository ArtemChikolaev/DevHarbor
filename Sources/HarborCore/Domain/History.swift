import Foundation

package struct HistoryOperation: Identifiable, Sendable {
    package let id: UUID
    package let title: String
    package let date: Date
    package let records: [Receipt]
    package var estimated: Bool { records[0].batchID == nil }
    package var bytes: Int64 { records.reduce(0) { $0 + ($1.bytes ?? 0) } }

    package static func group(_ history: [Receipt]) -> [Self] {
        var batches: [UUID: [Receipt]] = [:]
        var previous: Receipt?
        var legacyID: UUID?
        for record in history.sorted(by: { $0.date > $1.date }) {
            // Older versions saved each receipt independently, with no batch boundary.
            if let id = record.batchID {
                batches[id, default: []].append(record)
                legacyID = nil
            } else {
                if let previous, let id = legacyID, previous.trashed != nil, record.trashed != nil,
                   previous.date.timeIntervalSince(record.date) <= 3 {
                    batches[id, default: []].append(record)
                } else {
                    legacyID = record.id
                    batches[record.id] = [record]
                }
            }
            previous = record
        }
        return batches.map { id, records in
            let first = records[0]
            return Self(id: id, title: first.batchTitle ?? legacyTitle(records),
                        date: first.date, records: records)
        }.sorted { $0.date > $1.date }
    }

    private static func legacyTitle(_ records: [Receipt]) -> String {
        let applications = URL.homeDirectory.appending(path: "Applications").path + "/"
        if let app = records.compactMap(\.original).first(where: {
            $0.pathExtension.lowercased() == "app" &&
                ($0.path.hasPrefix("/Applications/") || $0.path.hasPrefix(applications))
        }) {
            return "Удаление приложения «\(app.deletingPathExtension().lastPathComponent)»"
        }
        if records.allSatisfy({ $0.original?.path.contains("/Library/Logs/") == true }) {
            return "Очистка журналов"
        }
        if records.allSatisfy({ $0.original?.path.contains("/Library/Caches/") == true }) {
            return "Очистка кэшей"
        }
        if records.allSatisfy({ $0.original?.path.contains("/Library/Developer/Xcode/DerivedData/") == true }) {
            return "Очистка сборок Xcode"
        }
        if records[0].trashed == nil { return "Удаление • " + records[0].title }
        return "Перенос в Корзину"
    }
}
