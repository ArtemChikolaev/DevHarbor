import Foundation

/// A MobileAsset is owned by macOS. Never turn its path into a cleanup candidate.
package struct RuntimeAsset: Identifiable, Sendable {
    package let url: URL
    package let build: String
    package let version: String
    package let bytes: Int64
    package var id: String { url.path }

    package static let root = URL(filePath: "/System/Library/AssetsV2/com_apple_MobileAsset_iOSSimulatorRuntime")

    static func scan(root: URL, installed: Set<String>) throws -> [Self] {
        let fm = FileManager.default
        var result: [Self] = []
        var seen = Set<Identity>()
        let folders: [String]
        do { folders = try fm.contentsOfDirectory(atPath: root.path) }
        catch CocoaError.fileReadNoSuchFile { return [] }
        for name in folders where name.hasSuffix(".asset") {
            try Task.checkCancellation()
            let folder = root.appending(component: name)
            guard (try? Trash().identity(folder)) != nil else { continue }
            let plist = folder.appending(component: "Info.plist")
            var info = stat()
            guard lstat(plist.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size < 1_048_576,
                  let data = try? Data(contentsOf: plist),
                  let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let props = dict["MobileAssetProperties"] as? [String: Any],
                  let build = props["Build"] as? String, !build.isEmpty, !installed.contains(build),
                  let version = props["SimulatorVersion"] as? String, !version.isEmpty else { continue }
            let payload = folder.appending(component: "AssetData")
            guard (try? Trash().identity(payload)) != nil else { continue }
            for file in try fm.contentsOfDirectory(atPath: payload.path) where file.hasSuffix(".dmg") {
                let url = payload.appending(component: file)
                guard let identity = try? Trash().identity(url), lstat(url.path, &info) == 0,
                      info.st_mode & S_IFMT == S_IFREG, seen.insert(identity).inserted else { continue }
                result.append(Self(url: url, build: build, version: version, bytes: info.st_blocks * 512))
            }
        }
        return result.sorted { $0.version.localizedStandardCompare($1.version) == .orderedDescending }
    }
}
