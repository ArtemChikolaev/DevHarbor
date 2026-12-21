import Darwin
import Foundation

/// fts_number belongs to the caller. Accumulate sizes on the way back up,
/// retaining only the first level and the largest files of the whole subtree.
package struct DiskScanner: Measuring {
    private let open: OpenFiles?
    private let captureDevice: Bool
    private let inspecting: Bool
    package init(inspecting: Bool = false) {
        open = nil
        captureDevice = false
        self.inspecting = inspecting
    }
    init(checking open: OpenFiles, captureDevice: Bool = false) {
        self.open = open
        self.captureDevice = captureDevice
        inspecting = false
    }

    package func measure(_ root: URL, details: Bool = true, progress: ProgressSink = { _ in }) throws -> Scan {
        try Task.checkCancellation()
        guard let path = strdup(root.path) else { throw HarborError("Недостаточно памяти.") }
        defer { free(path) }
        let paths: [UnsafeMutablePointer<CChar>?] = [path, nil]
        guard let tree = fts_open(paths, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else {
            throw HarborError("Не удалось открыть \(root.path)")
        }
        defer { fts_close(tree) }

        var scan = Scan()
        var rootDevice: dev_t?
        let owner = getuid()
        var links = Set<ino_t>()
        var clones = CloneAccounting()
        var threshold: Int64 = 0
        var latest: [Int] = []
        while let node = fts_read(tree) {
            let item = node.pointee
            let kind = Int32(item.fts_info)
            if kind == FTS_D {
                if item.fts_level == 0 { rootDevice = item.fts_statp.pointee.st_dev }
                // FTS_XDEV skips the contents of mounted volumes.
                if item.fts_statp.pointee.st_dev != rootDevice { scan.containsSpecialEntries = true }
                if item.fts_level <= 2 { try Task.checkCancellation() }
                node.pointee.fts_number = 0
                let depth = Int(item.fts_level)
                if latest.count <= depth { latest.append(0) }
                latest[depth] = 0
                continue
            }
            // Zero allocated bytes is not proof of emptiness (links, empty files, special files).
            if kind != FTS_DP { scan.directoriesOnly = false }
            scan.count += 1
            if scan.count % 1024 == 0 {
                try Task.checkCancellation()
                if scan.count % 16384 == 0 { progress(scan.count) }
            }
            guard kind == FTS_F || kind == FTS_DP else {
                scan.containsSpecialEntries = true
                if item.fts_level == 0 { throw HarborError("Нет доступа к \(root.path) или путь изменился.") }
                if captureDevice || [FTS_DNR, FTS_ERR, FTS_NS, FTS_DC].contains(kind) {
                    scan.skipped += 1
                    if details && !captureDevice && scan.skippedPaths.count < 20 {
                        scan.skippedPaths.append(String(cString: item.fts_path))
                    }
                }
                continue
            }
            let folder = kind == FTS_DP
            let info = item.fts_statp.pointee
            if !details { scan.revision.include(info) }
            if let open, (open.tracksOwners || !scan.hasOpenFiles), open.contains(info) {
                scan.hasOpenFiles = true
                if open.tracksOwners {
                    scan.openPIDs.formUnion(open.holders(info))
                    if scan.firstOpenName == nil {
                        let name = item.fts_path.advanced(by: Int(item.fts_pathlen) - Int(item.fts_namelen))
                        scan.firstOpenName = String(cString: name)
                    }
                }
            }
            if info.st_uid != owner { scan.mixedOwnership = true }
            // These fixed ASCII names occur rarely. Avoid allocating and lowercasing
            // a complete path for every four-, ten- or twelve-byte filename.
            let length = Int(item.fts_namelen)
            if length == 4 || (!folder && (length == 10 || length == 12)) {
                let name = item.fts_path.advanced(by: Int(item.fts_pathlen) - length)
                if length == 4 {
                    if strcasecmp(name, ".git") == 0 { scan.containsRepository = true }
                } else if strcasecmp(name, "docker.raw") == 0 || strcasecmp(name, "docker.qcow2") == 0 {
                    scan.containsDockerDisk = true
                }
            }
            if captureDevice {
                let path = String(cString: item.fts_path)
                scan.deviceContents[path] = FileState(info)
                if path.hasSuffix(".lock") { scan.hasOpenFiles = true }
            }
            let level = Int(item.fts_level)
            let modified = max(info.st_mtimespec.tv_sec, folder ? latest[level] : 0)
            if level > 0 { latest[level - 1] = max(latest[level - 1], modified) }
            else { scan.newestModification = modified }
            let duplicateLink = !folder && info.st_nlink > 1 && !links.insert(info.st_ino).inserted
            if duplicateLink && !inspecting { continue }
            // Cleanup checks need the full tree and its independent size. Only the disk
            // report attributes a shared stream to the first occurrence in this scan.
            if details, !inspecting, !folder, info.st_blocks > 0, clones.alreadyCounted(item.fts_path) {
                scan.duplicateClones += 1
                continue
            }
            let bytes = folder ? Int64(item.fts_number) : (duplicateLink ? 0 : info.st_blocks * 512)
            if item.fts_level == 0 {
                scan.isDirectory = folder
                scan.bytes = bytes
                continue
            }
            item.fts_parent.pointee.fts_number += Int(bytes)
            guard details else { continue }
            let large = !folder && bytes > threshold
            if item.fts_level == 1 || large {
                let url = URL(fileURLWithPath: String(cString: item.fts_path), isDirectory: folder)
                let entry = Entry(url: url, bytes: bytes, folder: folder, activity: .modified(modified))
                if item.fts_level == 1 { scan.children.append(entry) }
                if large {
                    scan.largest.append(entry)
                    if scan.largest.count >= 50 {
                        scan.largest.sort { $0.bytes > $1.bytes }
                        scan.largest = Array(scan.largest.prefix(50))
                        threshold = scan.largest.last?.bytes ?? 0
                    }
                }
            }
        }
        if errno != 0 { throw HarborError("Обход прерван. \(String(cString: strerror(errno)))") }
        try Task.checkCancellation()
        scan.children.sort { $0.bytes > $1.bytes }
        scan.largest.sort { $0.bytes > $1.bytes }
        return scan
    }
}
