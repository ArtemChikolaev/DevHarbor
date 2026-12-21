import Foundation

/// Only uninstall scans need the IDs of processes holding files.
struct OpenFiles: Sendable {
    private struct Key: Hashable {
        let device: UInt32
        let inode: UInt64
    }

    private struct WorkerFile: Hashable {
        let pid: pid_t
        let key: Key
    }

    private var keys = Set<Key>()
    private var owners: [Key: Set<pid_t>] = [:]
    let tracksOwners: Bool
    let created = ContinuousClock.now

    func contains(_ info: stat) -> Bool {
        keys.contains(Key(device: UInt32(bitPattern: info.st_dev), inode: info.st_ino))
    }

    func holders(_ info: stat) -> Set<pid_t> {
        owners[Key(device: UInt32(bitPattern: info.st_dev), inode: info.st_ino)] ?? []
    }

    static func executablePath(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        let bytes = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard bytes > 0,
              let path = String(bytes: buffer.prefix(Int(bytes)).map { UInt8(bitPattern: $0) }, encoding: .utf8)
        else { return nil }
        return URL(filePath: path).standardizedFileURL.path
    }

    private static let spotlightWorker = "/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/Metadata.framework/Versions/A/Support/mdworker_shared"

    init(forUninstall: Bool = false) throws {
        let task = Process()
        task.executableURL = URL(filePath: "/usr/sbin/lsof")
        task.arguments = ["-nP", "-a", "-u", String(getuid()), forUninstall ? "-FpcfaDilt" : "-FfDi"]
        try self.init(output: LocalCommands.output(task), forUninstall: forUninstall,
                      exited: { $0 > 0 && kill($0, 0) == -1 && errno == ESRCH }, executable: Self.executablePath)
    }

    init(output: Data, forUninstall: Bool, exited: (pid_t) -> Bool = { _ in false },
         executable: (pid_t) -> String?) throws {
        tracksOwners = forUninstall
        var device: UInt32?
        var pid: pid_t?
        var spotlight = false
        var mappings = Set<WorkerFile>()
        var reads = Set<WorkerFile>()
        var textMapping = false
        var unspecifiedAccess = false
        var readOnly = false
        var unlocked = false
        var regular = false
        for line in String(decoding: output, as: UTF8.self).split(separator: "\n") {
            switch line.first {
            case "p":
                pid = pid_t(line.dropFirst())
                spotlight = false
                device = nil
            case "c":
                // macOS indexes restored directories immediately. A name alone
                // is insufficient to exempt a process from the open-file check.
                spotlight = false
                if forUninstall, line == "cmdworker_shared", let pid {
                    // A short-lived worker can disappear while lsof finishes.
                    // A failed path lookup alone (e.g. EPERM) does not prove exit.
                    let path = executable(pid)
                    spotlight = path == Self.spotlightWorker || (path == nil && exited(pid))
                }
            case "f":
                device = nil
                textMapping = line == "ftxt"
                unspecifiedAccess = false
                readOnly = false
                unlocked = false
                regular = false
            case "a":
                readOnly = line == "ar"
                unspecifiedAccess = line == "a "
            case "l": unlocked = line == "l "
            case "t": regular = line == "tREG"
            case "D": device = line.hasPrefix("D0x") ? UInt32(line.dropFirst(3), radix: 16) : nil
            case "i":
                guard let device, let inode = UInt64(line.dropFirst()) else { continue }
                let key = Key(device: device, inode: inode)
                if spotlight, unlocked, regular, let pid {
                    let file = WorkerFile(pid: pid, key: key)
                    if textMapping && unspecifiedAccess {
                        mappings.insert(file)
                        continue
                    }
                    if readOnly && !textMapping {
                        reads.insert(file)
                        continue
                    }
                }
                keys.insert(key)
                if tracksOwners, let pid { owners[key, default: []].insert(pid) }
            default: break
            }
        }
        // lsof also emits an ftxt mapping for a file the indexer is reading.
        // Exempt it only with an unlocked read by that same worker on that inode.
        for file in mappings.subtracting(reads) {
            keys.insert(file.key)
            owners[file.key, default: []].insert(file.pid)
        }
        guard !keys.isEmpty else {
            throw HarborError("Не удалось определить открытые файлы. Повторите поиск позже.")
        }
    }
}
