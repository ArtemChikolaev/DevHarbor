import Darwin
import Foundation

/// A running helper is identified by its executable and process birth time, never by its name.
package struct UninstallHelper: Sendable, Equatable, Identifiable {
    package let id: pid_t
    package let executable: URL
    let seconds: UInt64
    let micros: UInt64
    let file: Identity
    let agent: Agent?

    struct Agent: Sendable, Equatable {
        let domain: String
        let label: String
        let plist: URL
        let identity: Identity
        let contents: Data
    }

    package var serviceLabel: String? { agent?.label }

    private static func process(_ pid: pid_t) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard pid > 1, pid != getpid(),
              proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_uid == getuid(), info.pbi_ruid == getuid() else { return nil }
        return info
    }

    private static func launchctl(_ args: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/launchctl")
        process.arguments = args
        return String(decoding: try LocalCommands.output(process), as: UTF8.self)
    }

    static func matches(_ output: String, target: String, plist: URL, program: String, pid: pid_t) -> Bool {
        let lines = output.split(separator: "\n")
        guard lines.first == "\(target) = {" else { return false }
        // Only top-level launchctl fields count, not arguments or environment entries.
        return ["path = " + plist.path, "program = " + program, "pid = \(pid)",
                "type = LaunchAgent", "state = running"].allSatisfy { field in
            lines.contains { $0 == "\t" + field }
        }
    }

    static func identify(_ pid: pid_t, app: Application, home: URL, plists: [URL],
                         previous: [Self] = []) -> Self? {
        guard let info = process(pid), let path = OpenFiles.executablePath(pid) else { return nil }
        let url = URL(filePath: path)
        let bundled = path.hasPrefix(app.url.path + "/Contents/")
        let support = home.appending(path: "Library/Application Support")
        let inData = [app.name, app.bundleID, app.bundleName].compactMap { $0 }.contains {
            !$0.hasPrefix(".") && !$0.contains("/") && !$0.isEmpty &&
                path.hasPrefix(support.appending(component: $0).path + "/")
        }
        guard bundled || inData, let file = try? Trash().identity(url),
              path != Bundle(url: app.url)?.executableURL?.path else { return nil }
        var agent: Agent?
        for plist in plists where Installation.program(in: plist) == path {
            var st = stat()
            guard let identity = try? Trash().identity(plist), lstat(plist.path, &st) == 0,
                  st.st_uid == getuid(), st.st_mode & 0o022 == 0,
                  let data = try? Data(contentsOf: plist),
                  let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let label = dict["Label"] as? String, label + ".plist" == plist.lastPathComponent,
                  label.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9._-]*\z"#, options: .regularExpression) != nil,
                  !label.lowercased().hasPrefix("com.apple."),
                  bundled || label.hasPrefix(app.bundleID + ".") || label == app.bundleID else { continue }
            for domain in ["gui/\(getuid())", "user/\(getuid())"] {
                let target = domain + "/" + label
                guard let output = try? launchctl(["print", target]),
                      matches(output, target: target, plist: plist, program: path, pid: pid) else { continue }
                agent = Agent(domain: domain, label: label, plist: plist, identity: identity, contents: data)
                break
            }
            if agent != nil { break }
        }
        // A data directory can match by name alone. Only a registered, matching agent
        // is sufficient there. Never signal unrelated readers or a system service.
        let helper = Self(id: pid, executable: url, seconds: info.pbi_start_tvsec, micros: info.pbi_start_tvusec,
                          file: file, agent: agent)
        // A child can be reparented to launchd after the app quits. Only accept that
        // orphan if its PID, start time, executable and file identity still match.
        guard agent != nil || (bundled && (info.pbi_ppid != 1 || previous.contains(helper))) else { return nil }
        return helper
    }

    package static func available(in items: [Candidate], app: Application, exclusions: ExclusionPolicy) -> [Self] {
        let protected = items.filter { exclusions.excludes($0, app: app) }
        guard !protected.contains(where: { $0.id == app.id }) else { return [] }
        var seen = Set<pid_t>()
        return items.flatMap(\.openHelpers).filter { helper in
            seen.insert(helper.id).inserted && !protected.contains {
                $0.openPIDs.contains(helper.id) || $0.url == helper.agent?.plist
            }
        }
    }

    fileprivate func stop() async throws {
        guard let live = Self.process(id), live.pbi_start_tvsec == seconds, live.pbi_start_tvusec == micros,
              OpenFiles.executablePath(id) == executable.path,
              try Trash().identity(executable) == file else {
            throw HarborError("Процесс изменился. Проверьте файлы снова.")
        }
        if let agent {
            let target = agent.domain + "/" + agent.label
            guard let output = try? Self.launchctl(["print", target]),
                  Self.matches(output, target: target, plist: agent.plist, program: executable.path, pid: id),
                  try Trash().identity(agent.plist) == agent.identity,
                  try Data(contentsOf: agent.plist) == agent.contents else { throw HarborError("Служба изменилась.") }
            // Unload only this job for this login. KeepAlive would restart a signalled process.
            _ = try Self.launchctl(["bootout", agent.domain, agent.plist.path])
        } else if kill(id, SIGTERM) != 0 {
            throw HarborError("Не удалось завершить вспомогательный процесс.")
        }
        for _ in 0..<50 {
            guard let current = Self.process(id), current.pbi_start_tvsec == seconds,
                  current.pbi_start_tvusec == micros else { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw HarborError("Процесс ещё работает. Проверьте файлы снова.")
    }
}

extension Inventory {
    func helpers(for app: Application, items: [Candidate], previous: [UninstallHelper]) -> [UninstallHelper] {
        let pids = Set(items.flatMap(\.openPIDs))
        guard !pids.isEmpty else { return [] }
        let support = home.appending(path: "Library/Application Support")
        let plists = items.compactMap(\.url).flatMap { url -> [URL] in
            if url.deletingLastPathComponent().path == home.appending(path: "Library/LaunchAgents").path { return [url] }
            guard url.deletingLastPathComponent().path == support.path else { return [] }
            return ((try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "plist" }
        }
        return pids.sorted().compactMap {
            UninstallHelper.identify($0, app: app, home: home, plists: plists, previous: previous)
        }
    }

    // macOS may replace the plist several seconds after exit and update its
    // metadata again about five seconds later. Wait before taking the snapshot.
    // Never accept a replacement after confirmation.
    package func waitForExitWrites(of app: Application, since exit: ContinuousClock.Instant) async throws {
        let preferences = home.appending(path: "Library/Preferences/\(app.bundleID).plist")
        let delay: Duration = FileManager.default.fileExists(atPath: preferences.path) ? .seconds(6) : .milliseconds(700)
        try await Task.sleep(until: exit + delay, clock: .continuous)
    }

    package func inspectComponents(of app: Application, sharedID: Bool, exitedAt: ContinuousClock.Instant?) async throws -> Findings {
        if let exitedAt { try await waitForExitWrites(of: app, since: exitedAt) }
        var result = try related(to: app, sharedID: sharedID)
        for _ in 0..<2 {
            guard result.items.contains(where: { $0.openComponentName != nil && $0.openHelpers.isEmpty }) else { break }
            try await Task.sleep(for: .milliseconds(400))
            result = try related(to: app, sharedID: sharedID)
        }
        return result
    }

    package func stopHelpers(for app: Application, previous: [UninstallHelper], exclusions: ExclusionPolicy,
                             validate: @Sendable () throws -> Void) async throws -> Findings {
        var known = previous
        var attempted = Set<pid_t>()
        var errors: [pid_t: String] = [:]
        var batches = 0
        var retries = 2
        // A KeepAlive job may restart under a different PID as the main app exits.
        // Re-discover once after the first batch, without repeatedly signalling a stubborn process.
        while true {
            try Task.checkCancellation()
            try validate()
            let result = try related(to: app, sharedID: false, previousHelpers: known)
            let current = UninstallHelper.available(in: result.items, app: app, exclusions: exclusions)
            if current.isEmpty {
                guard retries > 0, result.items.contains(where: { $0.openComponentName != nil }) else { return result }
                retries -= 1
                try await Task.sleep(for: .milliseconds(400))
                continue
            }
            let pending = current.filter { !attempted.contains($0.id) }
            guard batches < 2, !pending.isEmpty else {
                let details = current.map { helper in
                    let reason = errors[helper.id] ?? "Процесс снова запущен."
                    return "\(helper.executable.lastPathComponent) · \(reason)"
                }
                throw HarborError(details.joined(separator: "\n"))
            }
            batches += 1
            known = current
            for helper in pending {
                try Task.checkCancellation()
                try validate()
                attempted.insert(helper.id)
                // One process may exit with another. The next scan verifies the whole batch.
                do { try await helper.stop() }
                catch is CancellationError { throw CancellationError() }
                catch { errors[helper.id] = error.localizedDescription }
            }
        }
    }
}
