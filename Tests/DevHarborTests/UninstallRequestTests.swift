import Foundation
import Testing
@testable import HarborCore
@testable import DevHarbor

@Test func quitMatchesInstalledBundleOrVerifiedSteamClientOnly() {
    let home = URL(filePath: "/Users/test")
    let steam = Application(url: URL(filePath: "/Applications/Steam.app"), name: "Steam", bundleName: "Steam",
                            bundleID: "com.valvesoftware.steam", version: "6.1")
    let client = home.appending(path: "Library/Application Support/Steam/Steam.AppBundle/Steam")
    let executable = client.appending(path: "Contents/MacOS/steam_osx")
    func matches(_ bundle: URL?, id: String = steam.bundleID, binary: URL? = executable,
                 signed: Bool = true, app: Application = steam) -> Bool {
        UninstallRequest.matches(app, bundleID: id, bundle: bundle, executable: binary, home: home,
                                 verifyClient: { signed })
    }

    #expect(matches(steam.url, binary: nil, signed: false))
    #expect(matches(URL(filePath: "/System/Volumes/Data/Applications/Steam.app"), signed: false))
    #expect(matches(client))
    #expect(!matches(client, signed: false))
    #expect(!matches(client, binary: client.appending(path: "Contents/MacOS/ipcserver")))
    #expect(!matches(client, id: "com.valvesoftware.steam.helper"))
    #expect(!matches(nil))
    #expect(!matches(home.appending(path: "Downloads/Steam.app")))
    let copy = Application(url: URL(filePath: "/Applications/Other/Steam.app"), name: "Steam", bundleName: "Steam",
                           bundleID: steam.bundleID, version: steam.version)
    #expect(!matches(client, app: copy))
    let unrelated = Application(url: steam.url, name: "Steam", bundleName: "Steam", bundleID: "example.other", version: "1")
    #expect(!matches(client, id: unrelated.bundleID, app: unrelated))
}
