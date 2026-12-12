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
        case missing
        /// The front door refused this Mac's key, or it has none.
        case notPaired

        var errorDescription: String? {
            switch self {
            case .refused(let message), .otherAccount(let message): message
            // A Mac with no server yet (not connected, not set up) has nothing to name.
            case .noAnswer where knownServer == nil, .notPaired where knownServer == nil: "This Mac isn’t connected to a server."
            case .noAnswer: "\(serverName) is not answering."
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

    @MainActor static func call<Value: Decodable>(_ action: String, _ fields: [String: Any] = [:],
                                       timeout: TimeInterval = 25) async throws -> Value {
        // What a screen opens with comes in one reply, for all its calls at once.
        // One that doesn't decode is asked for again, so the screen still fills in.
        if action != "screen", Reach.shared.isOnline, let ready = await Screens.shared.reply(action, fields),
           let value: Value = try? decode(ready) { return value }
        let body = try JSONSerialization.data(withJSONObject: fields.merging(["action": action]) { $1 })
        let output: Data
        do {
            // Offline, only the ping goes to the server; the rest answer at once, from
            // what was last read if it is kept.
            guard action == "ping" || Reach.shared.isOnline else { throw Failure.noAnswer }
            let asked = Date.now
            do {
                output = try await send(body, timeout: timeout, ping: action == "ping")
                Reach.shared.answered()
            } catch Failure.noAnswer {
                Reach.shared.unanswered(action, asked: asked)
                throw Failure.noAnswer
            } catch Failure.notPaired {
                throw Failure.notPaired     // Its key was taken away: Connection.removed has said so.
            } catch {
                Reach.shared.answered()
                throw error
            }
        } catch Failure.noAnswer {
            guard let kept = Remembered.reply(action, fields) else { throw Failure.noAnswer }
            return try decode(kept)
        }
        let value: Value = try decode(output)
        Remembered.keep(output, action, fields)
        Downloaded.shared.follow(action, output)
        return value
    }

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
        let (output, status) = try await run(executable, arguments, input: body, timeout: timeout)
        if status == 126 || status == 127 { throw Failure.missing }
        guard status == 0 else { throw Failure.noAnswer }
        return output
    }

    /// The helper's `download`: its reply's line, then a file, which goes into `file`. `start` sees the reply before
    /// any of the file is kept, and throws to stop it; `progress` hears the bytes kept so far, four times a second at
    /// most. The helper is ended when nothing has come for a minute, or when the task is cancelled. Throws unless the
    /// helper sent the whole file.
    static func save<Value: Decodable & Sendable>(_ fields: [String: Any], into file: URL,
                                                  start: @escaping @Sendable (Value) throws -> Void,
                                                  progress: @escaping @Sendable (Int) -> Void) async throws -> Value {
        if usesFrontDoor { return try await download(fields, into: file, start: start, progress: progress) }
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
    /// A minute without a byte ends it, as over ssh.
    private static func download<Value: Decodable>(_ fields: [String: Any], into file: URL, start: (Value) throws -> Void,
                                                   progress: (Int) -> Void) async throws -> Value {
        var request = try saveRequest(fields)
        request.timeoutInterval = 60
        let bytes: URLSession.AsyncBytes, response: URLResponse
        do { (bytes, response) = try await session.bytes(for: request) } catch { throw unanswered(error, request) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            var body = Data()
            for try await byte in bytes.prefix(100_000) { body.append(byte) }
            try await check(response, body)
            throw Failure.noAnswer
        }
        guard let header = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Media-Manager-Reply"),
              let line = Data(base64Encoded: header.replacing("-", with: "+").replacing("_", with: "/")
                                .padding(toLength: (header.count + 3) / 4 * 4, withPad: "=", startingAt: 0)) else {
            throw Failure.noAnswer
        }
        let reply: Value = try decode(line)
        try start(reply)
        FileManager.default.createFile(atPath: file.path, contents: nil)
        let out = try FileHandle(forWritingTo: file)
        defer { try? out.close() }
        // Written a megabyte at a time: one byte at a time would be far too many writes.
        var piece = Data(capacity: 1 << 20), kept = 0, told = Date.distantPast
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
            throw unanswered(error, request)
        }
        try out.write(contentsOf: piece)
        progress(kept + piece.count)
        return reply
    }

    static func run(_ executable: String, _ arguments: [String], input: Data,
                    timeout: TimeInterval) async throws -> (Data, Int32) {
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
                let stop = DispatchWorkItem { kill(pid, SIGKILL) }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: stop)
                try? stdin.fileHandleForWriting.write(contentsOf: input)
                try? stdin.fileHandleForWriting.close()
                let output = (try? stdout.fileHandleForReading.readToEnd()) ?? Data()
                process.waitUntilExit()
                stop.cancel()
                continuation.resume(returning: (output, process.terminationStatus))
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

    static func read() -> Helper.Pairing? {
        if let file { return (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Helper.Pairing.self, from: $0) } }
        var found: AnyObject?
        let status = SecItemCopyMatching(query.merging([kSecReturnData as String: true,
                                                        kSecMatchLimit as String: kSecMatchLimitOne]) { $1 } as CFDictionary, &found)
        guard status == errSecSuccess, let data = found as? Data else { return nil }
        return try? JSONDecoder().decode(Helper.Pairing.self, from: data)
    }

    static func write(_ pairing: Helper.Pairing?) {
        let data = pairing.flatMap { try? JSONEncoder().encode($0) }
        if let file {
            if let data { try? data.write(to: file, options: .atomic) } else { try? FileManager.default.removeItem(at: file) }
            return
        }
        SecItemDelete(query as CFDictionary)
        guard let data else { return }
        SecItemAdd(query.merging([kSecValueData as String: data]) { $1 } as CFDictionary, nil)
    }
}
