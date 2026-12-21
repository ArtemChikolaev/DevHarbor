import AppKit
import HarborCore
import Security

struct UninstallRequest: Sendable {
    let app: Application
    let quitApp: Bool
    private let helpers: [UninstallHelper]
    private let instances: [NSRunningApplication]

    init(app: Application, quitApp: Bool, helpers: [UninstallHelper]) {
        self.app = app
        self.quitApp = quitApp
        self.helpers = helpers
        instances = quitApp ? NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID) : []
    }

    var title: String {
        quitApp ? "Завершить \(app.name) и фоновые процессы?" : "Остановить фоновые процессы \(app.name)?"
    }

    var detail: String {
        var lines: [String] = []
        if quitApp { lines.append("Сохраните изменения в \(app.name). После выхода DevHarbor проверит оставшиеся процессы.") }
        lines.append("DevHarbor остановит связанные процессы и выгрузит их службы из текущего сеанса. Фоновая работа может прерваться.")
        if !helpers.isEmpty {
            var list = helpers.prefix(4).map { helper in
                let name = helpers.count == 1 && !quitApp ? helper.executable.path : helper.executable.lastPathComponent
                return "\(name) · PID \(helper.id)" + (helper.serviceLabel.map { "\n\($0)" } ?? "")
            }
            if helpers.count > list.count { list.append("И ещё \(helpers.count - list.count)") }
            lines.append(list.joined(separator: "\n"))
        }
        lines.append("Удаление файлов подтверждается отдельно.")
        return lines.joined(separator: "\n\n")
    }

    static func matches(_ app: Application, bundleID: String?, bundle: URL?, executable: URL?,
                        home: URL, verifyClient: () throws -> Bool) rethrows -> Bool {
        guard bundleID == app.bundleID, let bundle else { return false }
        let path = comparisonPath(bundle.path)
        if path == comparisonPath(app.id) { return true }

        // Steam.app launches a separately updated client outside its own bundle.
        let client = home.appending(path: "Library/Application Support/Steam/Steam.AppBundle/Steam")
        guard app.bundleID == "com.valvesoftware.steam",
              ["/Applications/Steam.app", home.appending(path: "Applications/Steam.app").path].contains(comparisonPath(app.id)),
              path == comparisonPath(client.path), let executable,
              comparisonPath(executable.path) == comparisonPath(client.appending(path: "Contents/MacOS/steam_osx").path)
        else { return false }
        return try verifyClient()
    }

    private func signedClient(_ pid: pid_t) -> Bool {
        let flags = SecCSFlags()
        var launcher: SecStaticCode?
        var requirement: SecRequirement?
        var client: SecCode?
        guard pid > 0,
              SecStaticCodeCreateWithPath(app.url as CFURL, flags, &launcher) == errSecSuccess, let launcher,
              SecCodeCopyDesignatedRequirement(launcher, flags, &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCheckValidity(launcher, flags, requirement) == errSecSuccess,
              SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: pid] as CFDictionary, flags, &client) == errSecSuccess,
              let client else { return false }
        return SecCodeCheckValidity(client, flags, requirement) == errSecSuccess
    }

    func run(inventory: Inventory, exclusions: ExclusionPolicy,
             validate: @Sendable () throws -> Void) async throws -> Findings {
        try validate()
        if quitApp {
            try await quit(inventory: inventory)
            try await inventory.waitForExitWrites(of: app, since: .now)
        }
        return try await inventory.stopHelpers(for: app, previous: helpers, exclusions: exclusions) {
            try validate()
            guard NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID).allSatisfy(\.isTerminated)
            else { throw HarborError("Приложение снова запущено. Сначала завершите его.") }
        }
    }

    private func quit(inventory: Inventory) async throws {
        let active = instances.filter { !$0.isTerminated }
        // Validate the entire snapshot before asking any instance to quit.
        for process in active {
            let matches = try Self.matches(app, bundleID: process.bundleIdentifier, bundle: process.bundleURL,
                                           executable: process.executableURL, home: inventory.home) {
                try inventory.sharedDataBlock(app) == nil && signedClient(process.processIdentifier)
            }
            guard matches else {
                if process.isTerminated { continue }
                let location = process.bundleURL.map { "\n\($0.path)" } ?? ""
                throw HarborError("Не удалось подтвердить, что запущена выбранная копия \(app.name). Завершите её вручную.\(location)")
            }
        }
        for process in active where !process.isTerminated {
            guard process.terminate() || process.isTerminated else {
                throw HarborError("Не удалось завершить \(app.name). Закройте приложение вручную.")
            }
        }
        for _ in 0..<150 {
            if instances.allSatisfy(\.isTerminated) { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw HarborError("Приложение ещё работает. Проверьте, не ожидает ли оно сохранения документов.")
    }
}
