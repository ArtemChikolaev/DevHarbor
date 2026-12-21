import Foundation
import Testing
@testable import HarborCore

@Test func uninstallIgnoresOnlyVerifiedUnlockedSpotlightReads() throws {
    let worker = "/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/Metadata.framework/Versions/A/Support/mdworker_shared"
    let read = "f9\nar\nl \ntREG\nD0x12\ni42\n"
    let prefix = "p10\ncmdworker_shared\nf0\nar\nl \ntCHR\nD0x12\ni1\n"
    var info = stat()
    info.st_dev = 18
    info.st_ino = 42
    func snapshot(_ descriptors: String, path: String? = worker, uninstall: Bool = true) throws -> OpenFiles {
        try OpenFiles(output: Data((prefix + descriptors).utf8), forUninstall: uninstall) { $0 == 10 ? path : nil }
    }

    #expect(try !snapshot(read).contains(info))
    #expect(try snapshot(read, uninstall: false).contains(info))
    #expect(try snapshot(read, path: nil).contains(info))
    #expect(try snapshot(read, path: "/tmp/mdworker_shared").contains(info))
    for (field, replacement) in [("ar", "au"), ("ar", "aw"), ("l ", "lR"), ("tREG", "tDIR"),
                                 ("ar\n", ""), ("l \n", ""), ("tREG\n", "")] {
        let changed = read.replacingOccurrences(of: field, with: replacement)
        #expect(try snapshot(read + changed).holders(info) == [10])
    }
    #expect(try snapshot(read + "p11\ncOther\n" + read).holders(info) == [11])
}

@Test func exitedIndexerDoesNotBlockButUnknownAndActiveReadersDo() throws {
    let descriptor = "f3\nar\nl \ntREG\nD0x12\ni42\n"
    let prefix = "p9\nctest\nf0\nar\nl \ntCHR\nD0x12\ni1\np10\ncmdworker_shared\n"
    var info = stat()
    info.st_dev = 18
    info.st_ino = 42
    func readers(_ lines: String, exited: Bool = true) throws -> Set<pid_t> {
        try OpenFiles(output: Data((prefix + lines).utf8), forUninstall: true,
                      exited: { exited && $0 == 10 }, executable: { _ in nil }).holders(info)
    }
    #expect(try readers(descriptor).isEmpty)
    #expect(try readers(descriptor, exited: false) == [10])
    #expect(try readers(descriptor.replacingOccurrences(of: "ar", with: "au")) == [10])
    #expect(try readers(descriptor.replacingOccurrences(of: "l ", with: "lW")) == [10])
    #expect(try readers(descriptor + "p11\ncOther\n" + descriptor) == [11])
}

@Test func mappedSpotlightFileNeedsMatchingReadFromSameWorker() throws {
    let worker = "/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/Metadata.framework/Versions/A/Support/mdworker_shared"
    let prefix = "p10\ncmdworker_shared\nf0\nar\nl \ntCHR\nD0x12\ni1\n"
    let mapping = "ftxt\na \nl \ntREG\nD0x12\ni42\n"
    let read = "f3\nar\nl \ntREG\nD0x12\ni42\n"
    var info = stat()
    info.st_dev = 18
    info.st_ino = 42
    func holders(_ lines: String) throws -> Set<pid_t> {
        try OpenFiles(output: Data((prefix + lines).utf8), forUninstall: true) { _ in worker }.holders(info)
    }
    #expect(try holders(mapping + read).isEmpty)
    #expect(try holders(read + mapping).isEmpty)
    #expect(try holders(mapping) == [10])
    #expect(try holders(mapping + read.replacingOccurrences(of: "i42", with: "i43")) == [10])
    #expect(try holders(mapping + "p11\ncmdworker_shared\n" + read) == [10])
    #expect(try holders(mapping + read + "p11\ncOther\n" + read) == [11])
    #expect(try holders(mapping + read + read.replacingOccurrences(of: "ar", with: "aw")) == [10])
    #expect(try holders(mapping.replacingOccurrences(of: "l ", with: "lR") + read) == [10])
}
