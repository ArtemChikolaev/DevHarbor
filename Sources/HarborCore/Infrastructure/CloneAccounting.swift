import Darwin

/// A full APFS clone has its own inode, but shares a data stream with its siblings.
/// Keep IDs only for streams with multiple live references. A modified (partial)
/// clone may have its own stream, so the resulting size is still an estimate.
struct CloneAccounting {
    private var streams = Set<UInt64>()
    private var attributes: attrlist = {
        var list = attrlist()
        list.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        list.commonattr = UInt32(ATTR_CMN_RETURNED_ATTRS)
        list.forkattr = UInt32(ATTR_CMNEXT_CLONEID | ATTR_CMNEXT_CLONE_REFCNT)
        return list
    }()
    // getattrlist packs length (4), attribute_set_t (20), clone ID (8), ref count (4).
    private var buffer = [UInt32](repeating: 0, count: 9)
    private var supported = true

    mutating func alreadyCounted(_ path: UnsafePointer<CChar>) -> Bool {
        guard supported else { return false }
        let options = UInt32(FSOPT_ATTR_CMN_EXTENDED | FSOPT_NOFOLLOW)
        guard getattrlist(path, &attributes, &buffer, 36, options) == 0 else {
            if errno == ENOTSUP || errno == EINVAL { supported = false }
            return false
        }
        guard buffer[0] == 36, buffer[5] == attributes.forkattr, buffer[8] > 1 else { return false }
        let id = (UInt64(buffer[7]) << 32) | UInt64(buffer[6])
        return id != 0 && !streams.insert(id).inserted
    }
}
