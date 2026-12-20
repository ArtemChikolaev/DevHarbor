import Foundation

package struct Activity: Sendable, Hashable {
    package enum Source: String, Sendable {
        case launch = "Запуск"
        case usage = "Использование"
        case modified = "Изменение"
        case created = "Создание"
        case bootUnknown = "Запуск неизвестен • изменение"
    }
    package let date: Date
    package let source: Source

    package init(_ date: Date, source: Source) {
        self.date = date
        self.source = source
    }

    package func days(at now: Date) -> Int {
        max(0, Int(now.timeIntervalSince(date) / 86_400))
    }

    static func modified(_ seconds: Int) -> Activity? {
        seconds > 0 ? Activity(Date(timeIntervalSince1970: Double(seconds)), source: .modified) : nil
    }
}

package enum AgeFilter: String, CaseIterable, Sendable {
    case all = "Любой срок"
    case recent = "До 30 дней"
    case month = "30–90 дней"
    case old = "Свыше 90 дней"
    case unknown = "Без даты"

    package func matches(_ activity: Activity?, now: Date = Date()) -> Bool {
        guard let activity else { return self == .all || self == .unknown }
        let days = activity.days(at: now)
        switch self {
        case .all: return true
        case .recent: return days < 30
        case .month: return (30...90).contains(days)
        case .old: return days > 90
        case .unknown: return false
        }
    }
}

package extension Candidate {
    func isStaleDevice(now: Date = Date()) -> Bool {
        switch operation {
        case .simulator, .android:
            guard blockedReason == nil, let activity else { return false }
            let days = activity.days(at: now)
            guard activity.source == .launch else { return false }
            return (missingRuntime && days >= 30) || days > 90
        default: return false
        }
    }
}
