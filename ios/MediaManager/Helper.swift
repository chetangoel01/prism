import Security
import UIKit
import os

/// Talks to the helper on the server through its front door (FrontDoor.swift), inside the tailnet, with this phone's own
/// key. The same calls, fields and replies as the Mac's Helper.
nonisolated enum Helper {
    enum Failure: LocalizedError {
        case refused(String)
        /// The front door's 403: this phone is on the tailnet under someone else's login.
        case otherAccount(String)
        case noAnswer
        case missing
        case notPaired

        var errorDescription: String? {
            switch self {
            case .refused(let message), .otherAccount(let message): message
            case .noAnswer: "\(serverName) is not answering."
            case .missing: "The helper is not installed on \(serverName)."
            case .notPaired: "This \(device) isn’t connected to \(serverName)."
            }
        }
    }

    /// The server's own name, for everything the app says about it. Before it is known: the ts.net name's first part,
    /// or its address.
    static var serverName: String {
        pairing?.serverName ?? pairing?.server.host().map { $0.hasSuffix(".ts.net") ? String($0.prefix { $0 != "." }) : $0 }
            ?? "the server"
    }

    /// "iPhone" or "iPad", as this device calls itself on screen. From its model number rather than UIDevice, which
    /// only the main actor reads, as an error's words are made anywhere.
    static let device: String = {
        var system = utsname()
        uname(&system)
        let machine = withUnsafeBytes(of: system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return (ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? machine).hasPrefix("iPad") ? "iPad" : "iPhone"
    }()
    static var kind: String { device == "iPad" ? "ipad" : "iphone" }
    /// This device as the server knows it, as it was named when it was paired: where it plays and reads.
    static var deviceName: String { pairing?.name ?? "iPhone" }

    private static let saved = OSAllocatedUnfairLock<Pairing?>(initialState: Keychain.read())
    static var pairing: Pairing? { saved.withLock { $0 } }

    static func keep(_ pairing: Pairing?) {
        saved.withLock { $0 = pairing }
        Keychain.write(pairing)
    }

    /// Whether the server can be reached, so a download plays at once without waiting for it.
    @MainActor static var isAnswering: Bool { Reach.shared.isOnline }

    @MainActor static func call<Value: Decodable>(_ action: String, _ fields: [String: Any] = [:],
                                                timeout: TimeInterval = 25) async throws -> Value {
        // What a screen opens with comes in one reply, for all its calls at once.
        // One that doesn't decode is asked for again, so the screen still fills in.
        if action != "screen", Reach.shared.isOnline, let ready = await Screens.shared.reply(action, fields),
           let value: Value = try? decode(ready) { return value }
        let body = try JSONSerialization.data(withJSONObject: fields.merging(["action": action]) { $1 })
        let request = try callRequest(body, timeout: timeout)
        let output: Data
        do {
            // Offline, only the ping goes to the server; the rest answer at once, from
            // what was last read if it is kept.
            guard action == "ping" || Reach.shared.isOnline else { throw Failure.noAnswer }
            let asked = Date.now
            do {
                if action == "ping" { output = try await fetch(request, on: pingSession) } else { output = try await untilAway(request) }
                Reach.shared.answered()
            } catch Failure.noAnswer {
                Reach.shared.unanswered(action, asked: asked)
                throw Failure.noAnswer
            } catch let error as Failure {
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

    private static let subtitleLog = Logger(subsystem: AppID.name, category: "subtitles")

    /// The reply, or no answer as soon as the server is found to be away, not at the end of a long timeout.
    @MainActor private static func untilAway(_ request: URLRequest) async throws -> Data {
        try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask { try await fetch(request) }
            group.addTask { try await away() }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }

    @MainActor private static func away() async throws -> Data {
        while Reach.shared.isOnline { try await Task.sleep(for: .milliseconds(500)) }
        throw Failure.noAnswer
    }

    /// Exchanges a code made on a Mac for this phone's own key, and keeps it.
    @MainActor static func pair(server: URL, code: String, name: String) async throws {
        struct Paired: Decodable { let key, id, name: String }
        let paired: Paired
        do { paired = try await ask(server, "POST", "pair", ["code": code, "name": name]) } catch Failure.noAnswer {
            throw Failure.refused("Couldn’t reach \(server.host() ?? "the server"). Check that Tailscale is on, on this \(device).")
        }
        keep(Pairing(server: server, key: paired.key, id: paired.id, name: paired.name))
        await refreshServer()
    }
}

/// The pairing, as one Keychain item that only this app reads, there after the first unlock so downloads carry on.
/// It's found by its service alone, whatever its account: builds before Dec 9, 2026 saved it under the server's name,
/// and the next write replaces that with "server", as the Mac's.
private nonisolated enum Keychain {
    private static var query: [String: Any] { [kSecClass as String: kSecClassGenericPassword,
                                               kSecAttrService as String: AppID.name + ".pairing"] }

    static func read() -> Helper.Pairing? {
        var found: AnyObject?
        let status = SecItemCopyMatching(query.merging([kSecReturnData as String: true,
                                                        kSecMatchLimit as String: kSecMatchLimitOne]) { $1 } as CFDictionary, &found)
        guard status == errSecSuccess, let data = found as? Data else { return nil }
        return try? JSONDecoder().decode(Helper.Pairing.self, from: data)
    }

    static func write(_ pairing: Helper.Pairing?) {
        SecItemDelete(query as CFDictionary)
        guard let pairing, let data = try? JSONEncoder().encode(pairing) else { return }
        SecItemAdd(query.merging([kSecAttrAccount as String: "server", kSecValueData as String: data,
                                  kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 } as CFDictionary, nil)
    }
}
