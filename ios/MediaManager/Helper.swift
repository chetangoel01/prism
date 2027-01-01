import Security
import UIKit
import os

/// Talks to the helper on the server through its front door (FrontDoor.swift), inside the tailnet or at its public door,
/// with this phone's own key. The same calls, fields and replies as the Mac's Helper.
nonisolated enum Helper {
    enum Failure: LocalizedError {
        case refused(String)
        /// The front door's 403: this phone is on the tailnet under someone else's login.
        case otherAccount(String)
        case noAnswer
        /// It answered with what this app can't read, as an app and a server of different ages can.
        case unreadable
        case missing
        case notPaired

        var errorDescription: String? {
            switch self {
            case .refused(let message), .otherAccount(let message): message
            case .noAnswer: "\(serverName) is not answering."
            case .unreadable: "This \(device) can’t read what \(serverName) sent. Update Prism here and on the server."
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

    /// "iPhone", "iPad" or "Apple TV", as this device calls itself on screen. From its model number rather than
    /// UIDevice, which only the main actor reads, as an error's words are made anywhere.
    static let device: String = {
        #if os(tvOS)
        return "Apple TV"
        #else
        var system = utsname()
        uname(&system)
        let machine = withUnsafeBytes(of: system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return (ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? machine).hasPrefix("iPad") ? "iPad" : "iPhone"
        #endif
    }()
    static var kind: String { device == "iPad" ? "ipad" : device == "Apple TV" ? "appletv" : "iphone" }

    /// What to check when the server doesn't answer: Tailscale, where this device reaches it through Tailscale, or the
    /// home network, where it reaches it there.
    static func whatToCheck(_ server: URL? = pairing?.server) -> String {
        if let server, isHome(server) {
            return "Check that this \(device) is on the same Wi-Fi as \(serverName), and that it’s awake."
        }
        return server.map(needsTailscale) ?? true ? "Check that Tailscale is on, on this \(device), and that \(serverName) is awake."
            : "Check that this \(device) is online, and that \(serverName) is awake."
    }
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

    /// A call, through the front door. The ping goes on a connection of its own (FrontDoor.swift, `pingSession`).
    static func send(_ body: Data, timeout: TimeInterval, ping: Bool = false) async throws -> Data {
        try await fetch(try callRequest(body, timeout: timeout), on: ping ? pingSession : session)
    }

    /// Exchanges a code made on a Mac for this phone's own key, and keeps it.
    @MainActor static func pair(server: URL, code: String, name: String) async throws {
        struct Paired: Decodable { let key, id, name: String }
        let paired: Paired
        do { paired = try await ask(server, "POST", "pair", ["code": code, "name": name, "kind": kind]) } catch Failure.noAnswer {
            throw Failure.refused("Couldn’t reach \(server.host() ?? "the server"). "
                + (needsTailscale(server) ? "Check that Tailscale is on, on this \(device)."
                    : isHome(server) ? "Check that this \(device) is on the same Wi-Fi as the server."
                    : "Check that this \(device) is online."))
        }
        keep(Pairing(server: server, key: paired.key, id: paired.id, name: paired.name, pin: Pins.shared.seen(server)))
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
