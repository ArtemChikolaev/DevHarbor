import Foundation

enum ProjectSafety {
    /// A manifest and output markers are not enough if a repository tracks files under this path.
    static func excludesTrackedFiles(_ folder: URL) -> Bool {
        var parent = folder.deletingLastPathComponent()
        while parent.path != "/" {
            var info = stat()
            let git = parent.appending(path: ".git")
            if lstat(git.path, &info) == 0 {
                guard [S_IFDIR, S_IFREG].contains(info.st_mode & S_IFMT) else { return false }
                let task = Process()
                task.executableURL = URL(filePath: "/usr/bin/git")
                task.arguments = ["--no-optional-locks", "--literal-pathspecs", "-c", "core.fsmonitor=false",
                                  "-C", parent.path, "ls-files", "--cached", "--", folder.path]
                task.environment = ["PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1",
                                    "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_TERMINAL_PROMPT": "0", "GIT_NO_LAZY_FETCH": "1"]
                guard let files = try? LocalCommands.output(task), files.isEmpty else { return false }
            } else if errno != ENOENT { return false }
            parent.deleteLastPathComponent()
        }
        return true
    }
}
