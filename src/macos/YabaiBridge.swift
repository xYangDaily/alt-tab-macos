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

    /// `fromIndex`/`toIndex` are yabai's 1-based Mission Control numbers, the same ones `Spaces.idsAndIndexes`
    /// reports; `toIndex` is where the desktop ends up, which is what a drag onto another column asks for.
    ///
    /// Unlike moving a window, this one is executed by the scripting addition inside Dock and cannot be done any other
    /// way: reordering desktops has no public API, and the private ones are refused to a normal process. Without the
    /// addition yabai answers `cannot ... due to an error with the scripting-addition` and exits 0.
    static func reorderSpace(fromIndex: Int, toIndex: Int, then: @escaping (Bool, String) -> Void) {
        guard fromIndex != toIndex else { return then(true, "") }
        guard let executable = executableURL else {
            return then(false, "no yabai executable found")
        }
        queue.async {
            guard probe(executable) else {
                return then(false, "yabai is not answering; start its daemon (yabai --start-service)")
            }
            run(executable, ["-m", "space", fromIndex.description, "--move", toIndex.description], then: then)
        }
    }

    /// The desktop names the user gave with `yabai -m space --label`, keyed by Space id. macOS itself has no name for
    /// a user Space, so this is the only source of one. Answers empty when yabai is absent, which the caller renders as
    /// the desktop's number.
    ///
    /// Cached for `labelsMaxAge`: the query spawns a process, and the answer changes only when the user sets a label.
    static func spaceLabels(then: @escaping ([UInt64: String]) -> Void) {
        if let cache = labelCache,
           Double(DispatchTime.now().uptimeNanoseconds - cache.at.uptimeNanoseconds) / 1_000_000_000 < labelsMaxAge {
            return then(cache.labels)
        }
        guard let executable = executableURL else { return then([:]) }
        queue.async {
            guard probe(executable) else { return then([:]) }
            run(executable, ["-m", "query", "--spaces"]) { succeeded, output in
                let labels = succeeded ? parseLabels(output) : [:]
                labelCache = (labels, DispatchTime.now())
                then(labels)
            }
        }
    }

    /// Moves the desktop holding `fromSpaceId` to the position of the one holding `toSpaceId`. The numbers are looked
    /// up in yabai's own `query --spaces` rather than derived from `Spaces.idsAndIndexes`: the command that executes the
    /// move numbers desktops itself, and with several displays the two enumerations are not guaranteed to agree. The
    /// Space ids are the CGS ones in both, so they are the stable key.
    static func reorderSpace(fromSpaceId: UInt64, toSpaceId: UInt64, then: @escaping (Bool, String) -> Void) {
        guard let executable = executableURL else { return then(false, "no yabai executable found") }
        queue.async {
            guard probe(executable) else {
                return then(false, "yabai is not answering; start its daemon (yabai --start-service)")
            }
            run(executable, ["-m", "query", "--spaces"]) { succeeded, output in
                guard succeeded, let indexes = spaceIndexes(output) else {
                    return then(false, "could not read the desktop numbering from yabai")
                }
                guard let from = indexes[fromSpaceId], let to = indexes[toSpaceId] else {
                    return then(false, "yabai does not know both desktops")
                }
                run(executable, ["-m", "space", from.description, "--move", to.description], then: then)
            }
        }
    }

    /// Creates a desktop at the end of the display's spaces. macOS has no public API for this either; the Space the
    /// user sees appear is the scripting addition's work.
    static func createSpace(then: @escaping (Bool, String) -> Void) {
        guard let executable = executableURL else { return then(false, "no yabai executable found") }
        queue.async {
            guard probe(executable) else {
                return then(false, "yabai is not answering; start its daemon (yabai --start-service)")
            }
            run(executable, ["-m", "space", "--create"], then: then)
        }
    }

    /// Creates a desktop and moves a window into it, which is what dropping a card on the control past the last desktop
    /// asks for. The window has to be told an index, and a new desktop's index is only known once it exists, so this is
    /// create-then-read-then-move rather than one command.
    static func createSpace(withWindow wid: CGWindowID, then: @escaping (Bool, String) -> Void) {
        guard let executable = executableURL else { return then(false, "no yabai executable found") }
        queue.async {
            guard probe(executable) else {
                return then(false, "yabai is not answering; start its daemon (yabai --start-service)")
            }
            run(executable, ["-m", "query", "--spaces"]) { read, before in
                guard read, let existing = spaceIndexes(before) else {
                    return then(false, "could not read the desktops from yabai")
                }
                run(executable, ["-m", "space", "--create"]) { created, message in
                    guard created else { return then(false, message) }
                    run(executable, ["-m", "query", "--spaces"]) { listed, after in
                        guard listed, let indexes = spaceIndexes(after),
                              let added = indexes.keys.first(where: { existing[$0] == nil }),
                              let index = indexes[added] else {
                            return then(false, "yabai did not report the desktop it just created")
                        }
                        run(executable, ["-m", "window", wid.description, "--space", index.description], then: then)
                    }
                }
            }
        }
    }

    /// Switches to the desktop holding `spaceId`. Like every structural Space operation this is executed by the
    /// scripting addition inside Dock: measured on 26.7.3, macOS exports no private API for it any more
    /// (`SLSManagedDisplaySetCurrentSpace` does not even link), so yabai is the only path.
    ///
    /// `--focus` takes its selector *after* the flag (`space --focus 3`), unlike `--move` and `--destroy`. Getting that
    /// the wrong way round answers "value '' is not a valid option for SPACE_SEL".
    static func focusSpace(spaceId: UInt64, then: @escaping (Bool, String) -> Void) {
        guard let executable = executableURL else { return then(false, "no yabai executable found") }
        queue.async {
            guard probe(executable) else {
                return then(false, "yabai is not answering; start its daemon (yabai --start-service)")
            }
            run(executable, ["-m", "query", "--spaces"]) { succeeded, output in
                guard succeeded, let indexes = spaceIndexes(output), let index = indexes[spaceId] else {
                    return then(false, "yabai does not know that desktop")
                }
                run(executable, ["-m", "space", "--focus", index.description], then: then)
            }
        }
    }

    /// Destroys the desktop holding `spaceId`, which macOS does by moving its windows to the desktop next to it. It
    /// refuses on the last desktop of a display, on a fullscreen Space, and while the display animates or Mission
    /// Control is open; yabai's message says which.
    static func destroySpace(spaceId: UInt64, then: @escaping (Bool, String) -> Void) {
        guard let executable = executableURL else { return then(false, "no yabai executable found") }
        queue.async {
            guard probe(executable) else {
                return then(false, "yabai is not answering; start its daemon (yabai --start-service)")
            }
            run(executable, ["-m", "query", "--spaces"]) { succeeded, output in
                guard succeeded, let indexes = spaceIndexes(output), let index = indexes[spaceId] else {
                    return then(false, "yabai does not know that desktop")
                }
                run(executable, ["-m", "space", index.description, "--destroy"], then: then)
            }
        }
    }

    /// The position yabai gives each Space, keyed by Space id.
    private static func spaceIndexes(_ json: String) -> [UInt64: Int]? {
        guard let data = json.data(using: .utf8),
              let spaces = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        var indexes = [UInt64: Int]()
        for space in spaces {
            guard let id = space["id"] as? NSNumber, let index = space["index"] as? NSNumber else { continue }
            indexes[id.uint64Value] = index.intValue
        }
        return indexes
    }

    private static let labelsMaxAge: TimeInterval = 10
    private static var labelCache: (labels: [UInt64: String], at: DispatchTime)?

    private static func parseLabels(_ json: String) -> [UInt64: String] {
        guard let data = json.data(using: .utf8),
              let spaces = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [:] }
        var labels = [UInt64: String]()
        for space in spaces {
            guard let id = space["id"] as? NSNumber, let label = space["label"] as? String,
                  !label.isEmpty else { continue }
            labels[id.uint64Value] = label
        }
        return labels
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
