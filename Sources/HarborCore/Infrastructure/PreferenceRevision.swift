import CryptoKit
import Foundation

/// macOS can update the status-change time long after the last preferences write.
/// Keep only a digest in the preview. Unknown or unstable files use the strict tree revision.
struct PreferenceRevision: Equatable, Sendable {
    private let digest: SHA256.Digest
    private let metadata: TreeRevision
    private let mode: mode_t
    private let group: gid_t
    private let flags: UInt32

    init?(_ url: URL, home: URL, revision: TreeRevision) {
        guard url.pathExtension == "plist",
              url.deletingLastPathComponent().path == home.appending(path: "Library/Preferences").path else { return nil }
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_nlink == 1, info.st_size > 0, info.st_size <= 1024 * 1024 else { return nil }
        var before = TreeRevision()
        before.include(info)
        guard before == revision, let data = try? handle.read(upToCount: Int(info.st_size)),
              data.count == info.st_size, fstat(fd, &info) == 0 else { return nil }
        var after = TreeRevision()
        after.include(info)
        guard after == before else { return nil }
        info.st_ctimespec = timespec()
        var stable = TreeRevision()
        stable.include(info)
        metadata = stable
        mode = info.st_mode
        group = info.st_gid
        flags = info.st_flags
        digest = SHA256.hash(data: data)
    }
}
