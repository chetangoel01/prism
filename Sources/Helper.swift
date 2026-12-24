import Foundation
import Security
import SystemConfiguration
import os

/// Runs the helper on the server: directly when this Mac is the server; through its front door with this Mac's own
/// key, once it connected with Connect (FrontDoor.swift); else over ssh to the saved host, for a Mac that reaches the
/// server with its own ssh key. A Mac with a key from Connect doesn't try ssh first. What someone types goes to the
/// helper's standard input or the request's body, never into a command.
nonisolated enum Helper {
    enum Failure: LocalizedError {
        case refused(String)
        /// The front door's 403: this Mac is on the tailnet under someone else's login.
        case otherAccount(String)
        case noAnswer
        /// It answered with what this app can't read, as an app and a server of different ages can.
        case unreadable
        case missing
        /// The front door refused this Mac's key, or it has none.
        case notPaired

        /// Nothing came back, or it was cut off part way: worth asking again, unlike a refusal.
        var isNoAnswer: Bool { if case .noAnswer = self { true } else { false } }

        var errorDescription: String? {
            switch self {
            case .refused(let message), .otherAccount(let message): message
            // A Mac with no server yet (not connected, not set up) has nothing to name.
            case .noAnswer where knownServer == nil, .notPaired where knownServer == nil: "This Mac isn’t connected to a server."
            case .noAnswer: "\(serverName) is not answering."
            case .unreadable: "This Mac can’t read what \(serverName) sent. Update Prism here and on the server."
            case .missing: "The helper is not installed on \(serverName)."
            case .notPaired: "This Mac isn’t connected to \(serverName)."
            }
        }
    }

    /// The server's name in what the app says: as it said when this Mac connected, else the ssh host, which is its
    /// name, or this Mac's own when it is the server. A Mac with neither shows Connect, which names the servers it
    /// finds, and its failures say it has no server.
    static var serverName: String { knownServer ?? "the server" }
    private static var knownServer: String? {
        pairing.map { $0.serverName ?? $0.server.host() ?? "the server" }
            ?? route.map { $0.host ?? (SCDynamicStoreCopyComputerName(nil, nil) as String? ?? "this Mac") }
    }
    static let device = "Mac", kind = "mac"

    /// Where this Mac runs the helper, saved once where the app is installed (`defaults write <bundle id> helper …`):
    /// a path is a helper on this Mac, and host:path is one over ssh. Unset, it's the helper setup installs on this
    /// Mac, when that's there. Tests name the stand-in, which takes ssh's place and ignores where it's sent, so they
    /// never reach a helper on this Mac. Worked out at launch, and again once setup has installed the helper here.
    private static let found = OSAllocatedUnfairLock(initialState: findRoute())
    private static var route: (host: String?, path: String)? { found.withLock { $0 } }

    static func lookAgain() {
        let route = findRoute()
        found.withLock { $0 = route }
    }

    private static func findRoute() -> (host: String?, path: String)? {
        if ProcessInfo.processInfo.environment["MEDIA_MANAGER_SSH"] != nil { return ("Media Server", "helper.py") }
        let saved = UserDefaults.standard.string(forKey: "helper") ?? ""
        if !saved.hasPrefix("/"), let colon = saved.firstIndex(of: ":") {
            return (String(saved[..<colon]), String(saved[saved.index(after: colon)...]))
        }
        let path = saved.isEmpty ? URL.homeDirectory.appending(path: "media-server/state/helper.py").path : saved
        return FileManager.default.isExecutableFile(atPath: path) ? (nil, path) : nil
    }
    static var isLocal: Bool { route.map { $0.host == nil } ?? false }
    /// This Mac has a helper to run: its own, or one over ssh. Without one, only a key from Connect reaches a server.
    static var hasRoute: Bool { route != nil }
    static var usesFrontDoor: Bool { !isLocal && pairing != nil }
    /// This Mac reaches the server over ssh with its own key (not the tests' stand-in): it pairs itself with the front
    /// door (Connection.pairOverSSH), and its ssh stays for when the front door doesn't answer.
    static var hasSSH: Bool { route?.host != nil && ProcessInfo.processInfo.environment["MEDIA_MANAGER_SSH"] == nil }

    private static let saved = OSAllocatedUnfairLock<Pairing?>(initialState: Keychain.read())
    static var pairing: Pairing? { saved.withLock { $0 } }

    static func keep(_ pairing: Pairing?) {
        saved.withLock { $0 = pairing }
        Keychain.write(pairing)
    }

    /// Whether the server can be reached, so a downloaded title plays at once, without waiting on it.
    @MainActor static var isAnswering: Bool { Reach.shared.isOnline }

    /// A subtitle track as WebVTT, read by Jellyfin through the helper: the first time, out of the whole file, which
    /// takes minutes for a large one. A failure is logged and asked again once, two seconds later, after checking
    /// the server is there: one connection can drop, and an unanswered call can leave the app taking the server for
    /// gone (Reach), when the next call would fail without being sent.
    @MainActor static func subtitles(id: String, source: String, index: Int) async throws -> String {
        func attempt(_ number: Int) async throws -> String {
            struct Track: Decodable { let text: String }
            let asked = Date.now
            do {
                let track: Track = try await call("subtitles", ["id": id, "source": source, "index": index], timeout: 600)
                return track.text
            } catch {
                let seconds = Date.now.timeIntervalSince(asked), answering = Reach.shared.isOnline
                subtitleLog.error("""
                    Subtitles \(index, privacy: .public) of \(id, privacy: .public) didn’t load, try \(number, privacy: .public), \
                    after \(seconds, format: .fixed(precision: 1), privacy: .public) s, server taken to answer: \(answering, privacy: .public): \
                    \(String(describing: error), privacy: .public)
                    """)
                throw error
            }
        }
        do {
            return try await attempt(1)
        } catch {
            try await Task.sleep(for: .seconds(2))     // Throws if it was cancelled meanwhile.
            if !Reach.shared.isOnline { await Reach.shared.check() }
            return try await attempt(2)
        }
    }

    static let subtitleLog = Logger(subsystem: AppID.name, category: "subtitles")

    /// The helper on this Mac, else ssh to the saved host, or the stand-in tests name. With neither, nothing answers,
    /// as ssh to a server that isn't there doesn't, so the window shows Connect.
    private static func command() throws -> (String, [String]) {
        guard let route else { throw Failure.noAnswer }
        guard let host = route.host else { return (route.path, []) }
        return (ProcessInfo.processInfo.environment["MEDIA_MANAGER_SSH"] ?? "/usr/bin/ssh",
                ["-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=5", "-o", "ServerAliveInterval=15", host, route.path])
    }

    /// The ping goes over the front door on a connection of its own (FrontDoor.swift, `pingSession`).
    static func send(_ body: Data, timeout: TimeInterval, ping: Bool = false) async throws -> Data {
        if usesFrontDoor {
            do {
                return try await fetch(try callRequest(body, timeout: timeout), on: ping ? pingSession : session)
            } catch Failure.noAnswer where hasSSH {
                // The front door didn't answer: this Mac's own ssh may still reach the server.
            } catch Failure.notPaired where hasSSH {
                // Its key was removed (Connection.removed): ssh goes on, and it pairs again at the next launch.
            }
        }
        let (executable, arguments) = try command()
        let (output, status) = try await run(executable, arguments, input: body, timeout: timeout, endsWithTask: !isLocal)
        if status == 126 || status == 127 { throw Failure.missing }
        guard status == 0 else { throw Failure.noAnswer }
        return output
    }

    /// The helper's `download`: its reply's line, then a file, which goes into `file`. `start` sees the reply before
    /// any of the file is kept, and throws to stop it; `progress` hears the bytes kept so far, four times a second at
    /// most. The helper is ended when nothing has come for a minute, or when the task is cancelled. Throws unless the
    /// helper sent the whole file. Through the front door, what is already in `file` is kept and only the rest asked
    /// for, when `tag` (the front door's name for that making of it, which `tagged` hears) is still the one it has;
    /// else the file starts again from nothing. Over ssh it always does.
    static func save<Value: Decodable & Sendable>(_ fields: [String: Any], into file: URL, tag: String? = nil,
                                                  tagged: @escaping @Sendable (String?) -> Void = { _ in },
                                                  start: @escaping @Sendable (Value) throws -> Void,
                                                  progress: @escaping @Sendable (Int) -> Void) async throws -> Value {
        if usesFrontDoor {
            return try await download(fields, into: file, tag: tag, tagged: tagged, start: start, progress: progress)
        }
        tagged(nil)
        let body = try JSONSerialization.data(withJSONObject: fields.merging(["action": "download"]) { $1 })
        let (executable, arguments) = try command()
        let running = OSAllocatedUnfairLock<(pid: pid_t?, cancelled: Bool)>(initialState: (nil, false))
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(with: Result {
                        try copy(executable, arguments, body, into: file, running: running, start: start, progress: progress)
                    })
                }
            }
        } onCancel: {
            running.withLock {
                $0.cancelled = true
                if let pid = $0.pid { kill(pid, SIGTERM) }     // Lets the helper tell Jellyfin to stop encoding.
            }
        }
    }

    private static func copy<Value: Decodable>(_ executable: String, _ arguments: [String], _ body: Data, into file: URL,
                                               running: OSAllocatedUnfairLock<(pid: pid_t?, cancelled: Bool)>,
                                               start: (Value) throws -> Void, progress: (Int) -> Void) throws -> Value {
        let process = Process(), stdin = Pipe(), stdout = Pipe()
        process.executableURL = URL(filePath: executable)
        process.arguments = arguments
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { throw Failure.noAnswer }
        let pid = process.processIdentifier
        let cancelled = running.withLock {
            $0.pid = pid
            return $0.cancelled
        }
        defer {
            if process.isRunning { kill(pid, SIGTERM) }
            process.waitUntilExit()
        }
        if cancelled { throw CancellationError() }
        try? stdin.fileHandleForWriting.write(contentsOf: body)
        try? stdin.fileHandleForWriting.close()
        // A minute without a byte ends it: a link that went away can leave ssh waiting much longer.
        let heard = OSAllocatedUnfairLock(initialState: Date.now)
        let watch = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        watch.schedule(deadline: .now() + 10, repeating: 10)
        watch.setEventHandler { if heard.withLock({ $0.timeIntervalSinceNow < -60 }) { kill(pid, SIGTERM) } }
        watch.resume()
        defer { watch.cancel() }
        var line = Data(), reply: Value?, out: FileHandle?, bytes = 0, told = Date.distantPast
        defer { try? out?.close() }
        while let chunk = try stdout.fileHandleForReading.read(upToCount: 1 << 20), !chunk.isEmpty {
            heard.withLock { $0 = .now }
            var rest = chunk
            if reply == nil {
                line.append(chunk)
                guard let end = line.firstIndex(of: 0x0A) else {
                    if line.count > 2_000_000 { throw Failure.noAnswer }
                    continue
                }
                let value: Value = try decode(line[..<end])
                try start(value)
                FileManager.default.createFile(atPath: file.path, contents: nil)
                out = try FileHandle(forWritingTo: file)
                (reply, rest) = (value, line[(end + 1)...])
            }
            try out?.write(contentsOf: rest)
            bytes += rest.count
            // Four times a second at most: locally the file comes in hundreds of pieces a second.
            if told.timeIntervalSinceNow < -0.25 {
                told = .now
                progress(bytes)
            }
        }
        process.waitUntilExit()
        if running.withLock({ $0.cancelled }) { throw CancellationError() }
        if process.terminationStatus == 126 || process.terminationStatus == 127 { throw Failure.missing }
        guard let reply, process.terminationStatus == 0 else { throw Failure.noAnswer }
        return reply
    }

    /// The front door's /save, as `copy` takes the helper's download over ssh: the reply (in a header), then the file.
    /// A minute without a byte ends it, as over ssh. With part of the file already here and the tag it came under, only
    /// the rest is asked for (Range, If-Range): a 206 adds to the file, and a 200 (the front door made it anew, or
    /// keeps it no longer) writes it from the start. What came before a cut is kept, for the next try.
    private static func download<Value: Decodable>(_ fields: [String: Any], into file: URL, tag: String?,
                                                   tagged: (String?) -> Void, start: (Value) throws -> Void,
                                                   progress: (Int) -> Void) async throws -> Value {
        var request = try saveRequest(fields)
        request.timeoutInterval = 60
        let have = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        if let tag, have > 0 {
            request.setValue("bytes=\(have)-", forHTTPHeaderField: "Range")
            request.setValue(tag, forHTTPHeaderField: "If-Range")
        }
        let bytes: URLSession.AsyncBytes, response: URLResponse
        do { (bytes, response) = try await session.bytes(for: request) } catch { throw unanswered(error, request) }
        let answer = response as? HTTPURLResponse
        guard answer?.statusCode == 200 || answer?.statusCode == 206 else {
            var body = Data()
            for try await byte in bytes.prefix(100_000) { body.append(byte) }
            try await check(response, body)
            throw Failure.noAnswer
        }
        // A 206 goes on from the end of what is here, and nowhere else.
        let from = answer?.statusCode == 206 ? have : 0
        if from > 0, answer?.value(forHTTPHeaderField: "Content-Range")?.hasPrefix("bytes \(have)-") != true { throw Failure.noAnswer }
        guard let header = answer?.value(forHTTPHeaderField: "Media-Manager-Reply"),
              let line = Data(base64Encoded: header.replacing("-", with: "+").replacing("_", with: "/")
                                .padding(toLength: (header.count + 3) / 4 * 4, withPad: "=", startingAt: 0)) else {
            throw Failure.noAnswer
        }
        let reply: Value = try decode(line)
        tagged(answer?.value(forHTTPHeaderField: "ETag"))     // Before `start`, which keeps it with the reply's size.
        try start(reply)
        if from == 0 { FileManager.default.createFile(atPath: file.path, contents: nil) }
        let out = try FileHandle(forWritingTo: file)
        defer { try? out.close() }
        try out.seek(toOffset: UInt64(from))
        try out.truncate(atOffset: UInt64(from))
        // Written a megabyte at a time: one byte at a time would be far too many writes.
        var piece = Data(capacity: 1 << 20), kept = from, told = Date.distantPast
        progress(kept)
        do {
            for try await byte in bytes {
                piece.append(byte)
                guard piece.count == 1 << 20 else { continue }
                try out.write(contentsOf: piece)
                kept += piece.count
                piece.removeAll(keepingCapacity: true)
                if told.timeIntervalSinceNow < -0.25 {
                    told = .now
                    progress(kept)
                }
            }
        } catch {
            try? out.write(contentsOf: piece)     // What came is kept for the next try.
            throw unanswered(error, request)
        }
        try out.write(contentsOf: piece)
        progress(kept + piece.count)
        return reply
    }

    /// `endsWithTask` ends the process when the task is cancelled, as ssh's once the server is found to be away
    /// (`untilAway`), which ssh itself can take most of a minute to notice. Not a helper on this Mac, which may be in the
    /// middle of a change.
    static func run(_ executable: String, _ arguments: [String], input: Data, timeout: TimeInterval,
                    endsWithTask: Bool = false) async throws -> (Data, Int32) {
        let running = OSAllocatedUnfairLock<(pid: pid_t?, cancelled: Bool)>(initialState: (nil, false))
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let process = Process(), stdin = Pipe(), stdout = Pipe()
                    process.executableURL = URL(filePath: executable)
                    process.arguments = arguments
                    process.standardInput = stdin
                    process.standardOutput = stdout
                    process.standardError = FileHandle.nullDevice
                    do { try process.run() } catch {
                        continuation.resume(throwing: Failure.noAnswer)
                        return
                    }
                    let pid = process.processIdentifier
                    let isLate = running.withLock {
                        $0.pid = pid
                        return $0.cancelled
                    }
                    if isLate { kill(pid, SIGTERM) }
                    let stop = DispatchWorkItem { kill(pid, SIGKILL) }
                    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: stop)
                    try? stdin.fileHandleForWriting.write(contentsOf: input)
                    try? stdin.fileHandleForWriting.close()
                    let output = (try? stdout.fileHandleForReading.readToEnd()) ?? Data()
                    process.waitUntilExit()
                    stop.cancel()
                    let wasCancelled = running.withLock {
                        $0.pid = nil
                        return $0.cancelled
                    }
                    if wasCancelled {
                        continuation.resume(throwing: CancellationError())
                    } else {
                        continuation.resume(returning: (output, process.terminationStatus))
                    }
                }
            }
        } onCancel: {
            guard endsWithTask else { return }
            running.withLock {
                $0.cancelled = true
                if let pid = $0.pid { kill(pid, SIGTERM) }
            }
        }
    }
}

/// The pairing from Connect, as one item in this Mac's Keychain. Under tests, a file beside the stand-in's state, so a
/// preview never reads or changes the Keychain.
private nonisolated enum Keychain {
    private static let file = ProcessInfo.processInfo.environment["MEDIA_MANAGER_SSH"].map { _ in
        (ProcessInfo.processInfo.environment["MEDIA_MANAGER_FIXTURE_STATE"].map { URL(filePath: $0).deletingLastPathComponent() }
            ?? .temporaryDirectory).appending(path: "media-manager-pairing.json")
    }
    private static var query: [String: Any] { [kSecClass as String: kSecClassGenericPassword,
                                               kSecAttrService as String: AppID.name + ".pairing",
                                               kSecAttrAccount as String: "server"] }

    /// Read without asking first. An item saved by a build that isn't this one's kind (signed ad hoc, which trusts that
    /// build alone, or the first build signed by the team over one signed ad hoc) can't be read unless macOS asks whether
    /// it may, and the app would wait on the answer, unseen where nobody is at the Mac. A Mac with ssh needn't ask: it
    /// pairs itself again over ssh (Connection.pairOverSSH), and the new item trusts this build; nor does the server
    /// itself. One paired with Connect has no other way back, so macOS asks.
    static func read() -> Helper.Pairing? {
        if let file { return (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Helper.Pairing.self, from: $0) } }
        let asked = query.merging([kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]) { $1 } as CFDictionary
        var found: AnyObject?
        // kSecUseAuthenticationUISkip doesn't stop the file keychain asking; this does (Dec 12, 2026).
        SecKeychainSetUserInteractionAllowed(false)
        var status = SecItemCopyMatching(asked, &found)
        SecKeychainSetUserInteractionAllowed(true)
        if status == errSecAuthFailed || status == errSecInteractionNotAllowed {
            if Helper.hasSSH || Helper.isLocal { return nil }     // The server itself has no use for it.
            status = SecItemCopyMatching(asked, &found)
        }
        guard status == errSecSuccess, let data = found as? Data else { return nil }
        return try? JSONDecoder().decode(Helper.Pairing.self, from: data)
    }

    static func write(_ pairing: Helper.Pairing?) {
        let data = pairing.flatMap { try? JSONEncoder().encode($0) }
        if let file {
            if let data { try? data.write(to: file, options: .atomic) } else { try? FileManager.default.removeItem(at: file) }
            return
        }
        // The one before goes, even one this build couldn't read (a build signed by the team deletes one saved ad hoc
        // without asking), so the new one is saved trusting this build.
        SecKeychainSetUserInteractionAllowed(false)
        SecItemDelete(query as CFDictionary)
        SecKeychainSetUserInteractionAllowed(true)
        guard let data else { return }
        SecItemAdd(query.merging([kSecValueData as String: data]) { $1 } as CFDictionary, nil)
    }
}
