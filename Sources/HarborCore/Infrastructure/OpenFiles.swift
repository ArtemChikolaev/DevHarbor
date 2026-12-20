import Foundation

/// A single device/inode snapshot per pass. No process names, arguments or paths are collected.
struct OpenFiles: Sendable {
    private struct Key: Hashable {
        let device: UInt32
        let inode: UInt64
    }

    private var keys = Set<Key>()
    let created = ContinuousClock.now

    func contains(_ info: stat) -> Bool {
        keys.contains(Key(device: UInt32(bitPattern: info.st_dev), inode: info.st_ino))
    }

    init() throws {
        let task = Process()
        task.executableURL = URL(filePath: "/usr/sbin/lsof")
        task.arguments = ["-nP", "-a", "-u", String(getuid()), "-FDi"]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        try task.run()
        let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        var device: UInt32?
        for line in String(decoding: bytes, as: UTF8.self).split(separator: "\n") {
            if line.hasPrefix("D0x") {
                device = UInt32(line.dropFirst(3), radix: 16)
            } else if line.first == "i", let current = device, let inode = UInt64(line.dropFirst()) {
                keys.insert(Key(device: current, inode: inode))
            } else if line.first == "f" || line.first == "p" {
                device = nil
            }
        }
        guard task.terminationStatus == 0, !keys.isEmpty else {
            throw HarborError("Не удалось определить открытые файлы. Повторите поиск позже.")
        }
    }
}
