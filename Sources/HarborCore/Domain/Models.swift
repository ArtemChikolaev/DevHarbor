import Foundation

package struct HarborError: LocalizedError, Sendable {
    package let errorDescription: String?
    package init(_ detail: String) { errorDescription = detail }
}

package struct Entry: Identifiable, Sendable {
    package let url: URL
    package let bytes: Int64
    package let folder: Bool
    package var activity: Activity? = nil
    package var id: String { url.path }
}

package struct Scan: Sendable {
    package var isDirectory = false
    package var activity: Activity? { .modified(newestModification) }
    package var children: [Entry] = []
    package var largest: [Entry] = []
    package var bytes: Int64 = 0
    package var count = 0
    package var skipped = 0
    package var skippedPaths: [String] = []
    package var duplicateClones = 0
    var newestModification: Int = 0
    var revision = TreeRevision()
    var hasOpenFiles = false
    var firstOpenName: String?
    var openPIDs = Set<pid_t>()
    var directoriesOnly = true
    var containsSpecialEntries = false
    var mixedOwnership = false
    var containsRepository = false
    var containsDockerDisk = false
    var deviceContents: [String: FileState] = [:]

    var cleanupBlock: String? {
        if containsDockerDisk { return "Диск Docker" }
        if skipped > 0 { return "Нет доступа" }
        if hasOpenFiles { return "Используется" }
        if mixedOwnership || containsRepository { return "Есть чужие файлы или Git" }
        return nil
    }
}

/// Same-process change detector for cleanup previews. Directory enumeration order can
/// vary between scans, so combine individual metadata hashes without retaining paths.
struct TreeRevision: Sendable, Equatable {
    private var count = 0
    private var sum = 0

    mutating func include(_ info: stat) {
        var hash = Hasher()
        hash.combine(info.st_dev)
        hash.combine(info.st_ino)
        hash.combine(info.st_size)
        hash.combine(info.st_mtimespec.tv_sec)
        hash.combine(info.st_mtimespec.tv_nsec)
        hash.combine(info.st_ctimespec.tv_sec)
        hash.combine(info.st_ctimespec.tv_nsec)
        sum &+= hash.finalize()
        count += 1
    }
}

/// Captured only for AVDs. A directory timestamp alone misses writes to nested disk images.
struct FileState: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
    let size: off_t
    let modified: timespec
    let changed: timespec

    init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
        size = info.st_size
        modified = info.st_mtimespec
        changed = info.st_ctimespec
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.device == rhs.device && lhs.inode == rhs.inode && lhs.size == rhs.size &&
        lhs.modified.tv_sec == rhs.modified.tv_sec && lhs.modified.tv_nsec == rhs.modified.tv_nsec &&
        lhs.changed.tv_sec == rhs.changed.tv_sec && lhs.changed.tv_nsec == rhs.changed.tv_nsec
    }
}

package typealias ProgressSink = @Sendable (Int) -> Void
package protocol Measuring: Sendable {
    func measure(_ root: URL, details: Bool, progress: ProgressSink) throws -> Scan
}

package extension Measuring {
    func size(_ url: URL) throws -> Scan {
        try measure(url, details: false, progress: { _ in })
    }
}

package struct Identity: Codable, Hashable, Sendable {
    let device: Int32
    let inode: UInt64
    let created: Int
    let nanos: Int
}

package struct Application: Sendable, Identifiable, Hashable {
    package let url: URL
    package let name: String
    let bundleName: String?
    package let bundleID: String
    package let version: String
    package var activity: Activity? = nil
    package var id: String { url.path }

    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.bundleName == rhs.bundleName && lhs.bundleID == rhs.bundleID &&
            lhs.version == rhs.version && lhs.name == rhs.name
    }

    package func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

package enum Risk: String, Sendable {
    case disposable = "Устарело"
    case review = "Вручную"
    case cache = "Кэш"
    case data = "Данные"
    case possible = "По имени"
    case service = "Автозапуск"
    case permanent = "Без возврата"
}

package enum Operation: Sendable, Equatable {
    case trash(URL, Identity)
    case simulator(UUID)
    case runtime(RuntimeTarget)
    case android(String)
    case sdk(String)
    case image(String)
}

package struct Candidate: Identifiable, Sendable {
    package let title: String
    package let subtitle: String
    package let icon: String
    package let bytes: Int64?
    package let risk: Risk
    package let operation: Operation
    package var agent: StartupAgent?
    package var leftoverID: String?
    package var smartSource: SmartSource?
    var mergedCategories: Set<String> = []
    package var junk: JunkKind? = nil
    package var managedPaths: [URL] = []
    var webCacheRoot: URL? = nil
    // The full profile and its cache-only alternatives are mutually exclusive.
    package var includesProfile = false
    package var profileRoot: URL?
    var profileIdentity: Identity?
    package var requiresBundle: Bool { risk == .service || includesProfile }
    package var safeForJunkSelection: Bool {
        guard leftoverID == nil, blockedReason == nil, activity != nil else { return false }
        switch junk {
        case .temporary, .reports, .logs: return risk == .disposable
        case .caches, .packages, .derived: return risk == .cache
        default: return false
        }
    }
    package var activity: Activity? = nil
    package var cacheGroup: String? = nil
    var deviceFiles: [Identity] = []
    var deviceContents: [String: FileState] = [:]
    package var includeWithApp = false
    package var missingRuntime = false
    package var blockedReason: String? = nil
    package var openComponentName: String?
    var openPIDs = Set<pid_t>()
    package var openHelpers: [UninstallHelper] = []
    package var sdkVersion: String? = nil
    package var snapshotBytes: Int64? = nil
    package var dataBytes: Int64? = nil
    package var runtimeID: String?
    package var xcodeKind: XcodeKind?
    package var dockerInfo: DockerImageInfo?
    package var sdkUsers: [String] = []
    package var imagePaths: [String] = []
    var preferenceRevision: PreferenceRevision?
    var revision = TreeRevision()
    package var url: URL? {
        if case .trash(let url, _) = operation { return url }
        return nil
    }
    package var id: String {
        switch operation {
        case .trash(let url, _): return url.path
        case .runtime(let target): return "runtime:" + target.image.uuidString
        case .simulator(let uuid): return uuid.uuidString
        case .android(let name): return "avd:" + name
        case .sdk(let id): return "sdk:" + id
        case .image(let id): return id
        }
    }
}

package struct Findings: Sendable {
    package var items: [Candidate] = []
    package var notes: [String] = []
    package var dockerDiskBytes: Int64?
    package var buildCacheSize: String?
    package init() {}
}

package struct Receipt: Codable, Identifiable, Equatable, Sendable {
    package let id: UUID
    package let date: Date
    package let title: String
    package let bytes: Int64?
    package let original: URL?
    package let trashed: URL?
    package let identity: Identity?
    package var batchID: UUID? = nil
    package var bundleID: String? = nil
    package var batchTitle: String? = nil
    package var restored = false
}

package protocol Recycling: Sendable {
    func identity(_ url: URL) throws -> Identity
    func move(_ source: URL, expected: Identity) throws -> URL
    func restore(_ receipt: Receipt) throws
}

package protocol CommandRunning: Sendable {
    func run(_ tool: Tool, _ arguments: [String]) throws -> Data
}

package enum Tool: Sendable { case simulator, android, sdk, docker }
