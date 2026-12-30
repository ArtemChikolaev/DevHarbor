import Foundation
import Testing
@testable import HarborCore
@testable import DevHarbor

@Test func finderRetryRequiresPermissionErrorAndOriginalIdentity() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = folder.appending(path: "Demo.app")
    try Data([1]).write(to: source)
    let key = try Trash().identity(source)
    for code in [CocoaError.userCancelled, .fileNoSuchFile, .fileWriteNoPermission] {
        do {
            _ = try await WorkspaceTrash.move(source, expected: key, recycle: { _ in throw CocoaError(code) },
                                             finder: { _ in throw HarborError("Finder called") })
            Issue.record("Expected failure")
        } catch {
            #expect((error.localizedDescription == "Finder called") == (code == .fileWriteNoPermission))
        }
    }
    await #expect(throws: HarborError.self) {
        try await WorkspaceTrash.move(source, expected: key, recycle: { file in
            try Data([2]).write(to: file, options: .atomic)
            throw CocoaError(.fileWriteNoPermission)
        }, finder: { _ in Issue.record("Replaced file reached Finder"); return source })
    }
}

@Test func unverifiedFinderResponseIsRejected() async throws {
    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try Data([1]).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    let key = try Trash().identity(file)
    await #expect(throws: HarborError.self) {
        try await WorkspaceTrash.move(file, expected: key, recycle: { _ in throw POSIXError(.EACCES) },
                                      finder: { $0 })
    }
}

@Test func workspaceMustActuallyMoveBundleBeforeRemovingSupportFiles() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = folder.appending(path: "Demo.app")
    try Data([1]).write(to: source)
    let key = try Trash().identity(source)
    await #expect(throws: HarborError.self) {
        try await WorkspaceTrash.move(source, expected: key, recycle: { $0 },
                                      finder: { _ in Issue.record("Unexpected retry"); return source })
    }
}

@Test func workspaceRecognizesWrappedPermissionDenialWithoutRetryingCancellation() async throws {
    let source = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
    try Data([1]).write(to: source)
    defer { try? FileManager.default.removeItem(at: source) }
    let identity = try Trash().identity(source)
    for code in [NSFileWriteUnknownError, NSUserCancelledError, NSFileNoSuchFileError] {
        do {
            _ = try await WorkspaceTrash.move(source, expected: identity, recycle: { _ in
                throw NSError(domain: NSCocoaErrorDomain, code: code, userInfo: [
                    NSUnderlyingErrorKey: POSIXError(.EPERM) as NSError
                ])
            }, finder: { _ in throw MoveRefusal.automation })
            Issue.record("Expected failure")
        } catch {
            #expect((MoveRefusal.classify(error) == .automation) == (code == NSFileWriteUnknownError))
        }
    }
}
