import Cocoa

/// Delegates a window move between desktops to [yabai](https://github.com/koekeishiya/yabai), which is the only
/// implementation that actually moves other apps' windows on modern macOS: it ships a scripting addition injected
/// into Dock, and everything below macOS's private Space APIs is refused for a normal process (measured on 26.7.3:
/// `SLSMoveWindowsToManagedSpace` does nothing, `SLSSetWindowListWorkspace` answers `kCGErrorNotImplemented`).
///
/// Nothing here installs or injects anything: it uses the `yabai` the user already runs, and reports what that yabai
/// says when it refuses, instead of hiding the refusal.
enum YabaiBridge {
    private static let queue = DispatchQueue(label: "yabaiBridge", qos: .userInitiated)
    /// Where a yabai the user installed themselves usually lives. `~/bin` matters: the release tarball unpacks
    /// without an installer, so it is the one place that needs no administrator password, and the app launched from
    /// Finder has a minimal `PATH` that would never find it.
    private static var candidateURLs: [URL] {
        [FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("bin/yabai"),
         FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/yabai"),
         URL(fileURLWithPath: "/opt/homebrew/bin/yabai"),
         URL(fileURLWithPath: "/usr/local/bin/yabai")]
    }
    private static let probeTimeout: TimeInterval = 2
    /// Set once a probe answers yes, so the query is not repeated for every move. Only the positive answer is cached:
    /// yabai can start late or have its scripting addition loaded after AltTab launched.
    private static var availability: Bool?

    /// `spaceIndex` is yabai's 1-based desktop number, the same one `Spaces.idsAndIndexes` reports. The completion
    /// carries yabai's own message, which is what explains a refusal (it only acts on windows it holds an
    /// accessibility reference for, and says so).
    ///
    /// The window id goes through `description`, not `String(wid)`: the codebase defines
    /// `String.init(_ fourCharCode: FourCharCode)` for OSType decoding, and `FourCharCode` is `UInt32` — the same type
    /// as `CGWindowID` — so that initializer wins and turns the id into an empty string.
    static func moveWindow(_ wid: CGWindowID, toSpaceIndex spaceIndex: Int,
                           then: @escaping (Bool, String) -> Void) {
        guard let executable = executableURL else {
            return then(false, "no yabai executable found")
        }
        queue.async {
            guard probe(executable) else {
                return then(false, "yabai is installed but not answering; its scripting addition must be loaded (sudo yabai --load-sa)")
            }
            run(executable, ["-m", "window", wid.description, "--space", spaceIndex.description], then: then)
        }
    }

    private static var executableURL: URL? {
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            for directory in path.split(separator: ":") {
                let candidate = URL(fileURLWithPath: String(directory)).appendingPathComponent("yabai")
                if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
            }
        }
        return candidateURLs.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// A query is the honest liveness test: the binary can exist while the scripting addition is not loaded, and then
    /// every window command fails.
    private static func probe(_ executable: URL) -> Bool {
        if availability == true { return true }
        let answer = runSynchronously(executable, ["-m", "query", "--spaces"])
        if answer { availability = true }
        return answer
    }

    private static func run(_ executable: URL, _ arguments: [String],
                            then: @escaping (Bool, String) -> Void) {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch {
            return then(false, "\(error)")
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        then(process.terminationStatus == 0, String(data: data, encoding: .utf8) ?? "")
    }

    private static func runSynchronously(_ executable: URL, _ arguments: [String]) -> Bool {
        var succeeded = false
        let done = DispatchSemaphore(value: 0)
        run(executable, arguments) { ok, _ in
            succeeded = ok
            done.signal()
        }
        return done.wait(timeout: .now() + probeTimeout) == .success && succeeded
    }
}
