import Foundation

/// APFS can reclaim part of the occupied space. Used and available overlap.
package struct Volume: Sendable {
    package let name: String
    package let capacity: Int64
    package let used: Int64
    package let free: Int64
    package let available: Int64
    package var purgeable: Int64 { available - free }
    package var fraction: Double { capacity > 0 ? Double(used) / Double(capacity) : 0 }

    init(name: String, capacity: Int64, used: Int64?, free: Int64, important: Int64?) {
        self.name = name
        let total = max(0, capacity)
        self.capacity = total
        self.free = min(total, max(0, free))
        self.available = min(total, max(self.free, important ?? self.free))
        self.used = min(total - self.free, max(0, used ?? (total - self.free)))
    }

    package static func startup() -> Self {
        let root = URL(filePath: "/")
        let data = URL(filePath: "/System/Volumes/Data")
        let values = try? root.resourceValues(forKeys: [.volumeNameKey, .volumeTotalCapacityKey,
                                                       .volumeAvailableCapacityKey])
        let important = try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        let fallback = try? FileManager.default.attributesOfFileSystem(forPath: root.path)
        let total = values?.volumeTotalCapacity ?? (fallback?[.systemSize] as? NSNumber)?.intValue ?? 0
        let free = values?.volumeAvailableCapacity ?? (fallback?[.systemFreeSize] as? NSNumber)?.intValue ?? 0
        // Finder reports the startup volume group, excluding other APFS volumes in the container.
        var used: Int64?
        if let system = usage(root), let user = usage(data), system.device != user.device {
            used = system.bytes + user.bytes
        }
        return Volume(name: values?.volumeName ?? "Macintosh HD", capacity: Int64(total),
                      used: used, free: Int64(free), important: important?.volumeAvailableCapacityForImportantUsage)
    }

    private static func usage(_ url: URL) -> (device: dev_t, bytes: Int64)? {
        var info = statfs()
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.volattr = UInt32(ATTR_VOL_INFO) | UInt32(ATTR_VOL_SPACEUSED)
        // getattrlist packs an off_t directly after the 4-byte result length.
        var buffer = [UInt32](repeating: 0, count: 3)
        guard statfs(url.path, &info) == 0, getattrlist(url.path, &attributes, &buffer, 12, 0) == 0,
              buffer[0] == 12 else { return nil }
        let bytes = buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: Int64.self) }
        return (info.f_fsid.val.0, bytes)
    }
}
