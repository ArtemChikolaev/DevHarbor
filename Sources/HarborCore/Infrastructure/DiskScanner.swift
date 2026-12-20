import Darwin
import Foundation

/// fts_number belongs to the caller. Accumulate sizes on the way back up,
/// retaining only the first level and the largest files of the whole subtree.
package struct DiskScanner: Measuring {
    private let open: OpenFiles?
    package init() { open = nil }
    init(checking open: OpenFiles) { self.open = open }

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
        let owner = getuid()
        var links = Set<ino_t>()
        var clones = CloneAccounting()
        var threshold: Int64 = 0
        var latest: [Int] = []
        while let node = fts_read(tree) {
            let item = node.pointee
            let kind = Int32(item.fts_info)
            if kind == FTS_D {
                node.pointee.fts_number = 0
                let depth = Int(item.fts_level)
                if latest.count <= depth { latest.append(0) }
                latest[depth] = 0
                continue
            }
            scan.count += 1
            if scan.count % 1024 == 0 {
                try Task.checkCancellation()
                if scan.count % 16384 == 0 { progress(scan.count) }
            }
            guard kind == FTS_F || kind == FTS_DP else {
                if item.fts_level == 0 { throw HarborError("Нет доступа к \(root.path) или путь изменился.") }
                if [FTS_DNR, FTS_ERR, FTS_NS, FTS_DC].contains(kind) { scan.skipped += 1 }
                continue
            }
            let folder = kind == FTS_DP
            let info = item.fts_statp.pointee
            if let open {
                if open.contains(info) { scan.hasOpenFiles = true }
                if info.st_uid != owner { scan.mixedOwnership = true }
                if item.fts_namelen == 4 && String(cString: item.fts_path).hasSuffix("/.git") {
                    scan.containsRepository = true
                }
            }
            let level = Int(item.fts_level)
            let modified = max(info.st_mtimespec.tv_sec, folder ? latest[level] : 0)
            if level > 0 { latest[level - 1] = max(latest[level - 1], modified) }
            else { scan.newestModification = modified }
            if !folder && info.st_nlink > 1 && !links.insert(info.st_ino).inserted { continue }
            // Cleanup checks need the full tree and its independent size. Only the disk
            // report attributes a shared stream to the first occurrence in this scan.
            if details, !folder, info.st_blocks > 0, clones.alreadyCounted(item.fts_path) {
                scan.duplicateClones += 1
                continue
            }
            let bytes = folder ? Int64(item.fts_number) : info.st_blocks * 512
            if item.fts_level == 0 {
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
