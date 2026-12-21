import Foundation
import HarborCore

enum ProfileCategory: String, Codable, CaseIterable, Sendable {
    case junk = "Файлы и кэши"
    case xcode = "Xcode и SwiftPM"
    case simulators = "Среды и симуляторы"
    case android = "Android и Gradle"
    case flutter = "Flutter и Dart"
    case projects = "Проекты"
    case tools = "Другие инструменты"
    case leftovers = "Остатки приложений"
    case docker = "Docker"

    static func category(of item: Candidate) -> Self {
        switch item.operation {
        case .runtime, .simulator: return .simulators
        case .android, .sdk: return .android
        case .image: return .docker
        case .trash: break
        }
        if item.leftoverID != nil { return .leftovers }
        if item.smartSource == .projects || item.junk == .projects { return .projects }
        let path = item.id.lowercased()
        if item.xcodeKind != nil || item.junk == .derived || path.contains("/developer/xcode/") ||
            path.contains("/com.apple.dt.xcode") || path.contains("/org.swift.swiftpm") { return .xcode }
        if item.cacheGroup == "Flutter и Dart" || item.title == "Dart Analysis Server" ||
            path.contains("/.pub-cache/") || path.contains("/flutter/") { return .flutter }
        if path.contains("/.gradle/") || path.contains("/android/") || item.cacheGroup == "JVM и Android" { return .android }
        if item.smartSource == .tools || item.smartSource == .caches { return .tools }
        return .junk
    }
}

struct CleanupProfile: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var categories: Set<ProfileCategory>
    var minimumDays = 0
    var minimumMB = 0
    var onlySafe = false
    var excludedPaths: [String] = []

    static let quickID = UUID(uuidString: "D359539E-A626-4925-94BB-C00500000001")!
    static let presets: [Self] = [
        .init(id: quickID, name: "Быстрая очистка", categories: [.junk, .tools, .xcode, .android, .flutter], onlySafe: true),
        .init(name: "iOS Developer", categories: [.xcode, .simulators]),
        .init(name: "Android Developer", categories: [.android]),
        .init(name: "Flutter Developer", categories: [.flutter, .projects]),
        .init(name: "Docker Developer", categories: [.docker]),
        .init(name: "Генеральная уборка", categories: Set(ProfileCategory.allCases))
    ]

    func matches(_ item: Candidate, now: Date, exclusions: ExclusionPolicy) -> Bool {
        guard categories.contains(ProfileCategory.category(of: item)),
              !onlySafe || item.safeForJunkSelection,
              minimumDays == 0 || (item.activity?.days(at: now) ?? -1) >= minimumDays,
              minimumMB == 0 || (item.bytes ?? -1) / 1_000_000 >= minimumMB,
              !exclusions.excludes(item) else { return false }
        return true
    }

    var description: String {
        var parts = ProfileCategory.allCases.filter(categories.contains).map(\.rawValue)
        if minimumDays > 0 { parts.append("от \(minimumDays) дн.") }
        if minimumMB > 0 { parts.append("от \(minimumMB) МБ") }
        if onlySafe { parts.append("низкий риск") }
        if !excludedPaths.isEmpty { parts.append("исключений • \(excludedPaths.count)") }
        return parts.joined(separator: " · ")
    }
}

extension Model {
    func applyProfile(_ profile: CleanupProfile?) {
        guard !changing, !confirmation else { return }
        selected = []
        activeProfile = profile
        if page != .junk { navigate(.junk) }
        query = ""
        age = .all
        hideRecent = false
        smartFilter = .all
        if !busy && (stale || cancelled || scopeChanged || problem != nil) { reload() }
    }

    func saveProfile(_ profile: CleanupProfile) {
        var profiles = analytics.options.profiles
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) { profiles[index] = profile }
        else { profiles.append(profile) }
        analytics.options.profiles = profiles
        if activeProfile?.id == profile.id { selected = []; activeProfile = profile }
    }
}
