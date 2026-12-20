import Foundation

package struct LocalCommands: CommandRunning {
    package init() {}

    package func run(_ tool: Tool, _ arguments: [String]) throws -> Data {
        try Task.checkCancellation()
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        var env = ["HOME": home, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "en_US.UTF-8"]
        let process = Process()
        var prefix: [String] = []
        let program: String
        switch tool {
        case .simulator:
            program = "/usr/bin/xcrun"
            prefix = ["simctl"]
        case .android, .sdk:
            let sdk = "\(home)/Library/Android/sdk"
            program = "\(sdk)/cmdline-tools/latest/bin/" + (tool == .sdk ? "sdkmanager" : "avdmanager")
            env["ANDROID_HOME"] = sdk
            let runtime = "/Applications/Android Studio.app/Contents/jbr/Contents/Home"
            if fm.fileExists(atPath: runtime) { env["JAVA_HOME"] = runtime }
        case .docker:
            let paths = ["/Applications/Docker.app/Contents/Resources/bin/docker",
                         "/opt/homebrew/bin/docker", "/usr/local/bin/docker"]
            guard let docker = paths.first(where: fm.isExecutableFile) else {
                throw HarborError("Установите Docker Desktop или Docker CLI.")
            }
            guard let socket = ["\(home)/.docker/run/docker.sock", "/var/run/docker.sock"]
                .first(where: fm.fileExists) else {
                throw HarborError("Локальный Docker недоступен. Запустите Docker Desktop и обновите список.")
            }
            program = docker
            prefix = ["--host", "unix://" + socket]
        }
        guard fm.isExecutableFile(atPath: program) else {
            throw HarborError("Инструмент не найден. \(program)")
        }
        process.executableURL = URL(filePath: program)
        process.environment = env
        process.arguments = prefix + arguments
        return try Self.output(process, timeout: .seconds(90))
    }

    static func output(_ process: Process, timeout: Duration = .seconds(10)) throws -> Data {
        try Task.checkCancellation()
        let fm = FileManager.default
        let program = process.executableURL?.lastPathComponent ?? "CLI"
        process.standardInput = FileHandle.nullDevice
        // Separate files avoid pipe back-pressure and keep diagnostics out of JSON.
        let temp = fm.temporaryDirectory.appending(path: UUID().uuidString)
        try fm.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: temp) }
        let output = temp.appending(path: "stdout")
        let errors = temp.appending(path: "stderr")
        try Data().write(to: output)
        try Data().write(to: errors)
        let stdout = try FileHandle(forWritingTo: output)
        let stderr = try FileHandle(forWritingTo: errors)
        defer { try? stdout.close(); try? stderr.close() }
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        let deadline = ContinuousClock.now + timeout
        while process.isRunning {
            if Task.isCancelled || ContinuousClock.now > deadline {
                process.terminate()
                let grace = ContinuousClock.now + .seconds(2)
                while process.isRunning && ContinuousClock.now < grace { Thread.sleep(forTimeInterval: 0.05) }
                try Task.checkCancellation()
                throw HarborError("Нет ответа от \(program). Результат неизвестен. Проверьте состояние инструмента и обновите список.")
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        let data = try Data(contentsOf: output)
        guard process.terminationStatus == 0 else {
            let error = try Data(contentsOf: errors)
            let message = String(decoding: (error.isEmpty ? data : error).prefix(480), as: UTF8.self)
            throw HarborError(message.isEmpty ? "Код ошибки \(process.terminationStatus)" : message)
        }
        return data
    }
}
