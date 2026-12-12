import Foundation

/// A Tailscale login as the screens say it: "person", not "person@github".
nonisolated func person(_ login: String) -> String { login.hasSuffix("@github") ? String(login.dropLast(7)) : login }

/// The front door's HTTP, which the iPhone and iPad always use, and a Mac once it has connected with Connect: a call
/// or a download with this device's own key, and the addresses that need no key (/hello, /join, /pair). Each app keeps
/// the pairing itself (`pairing`, `keep`), names itself (`device`, `kind`) and says what a refused key means
/// (`Connection.shared.removed(by:)`).
nonisolated extension Helper {
    /// Where the front door is and this device's key, kept in the Keychain. Nothing about the server is built in. Its
    /// name and owner came with Connect from Dec 8, 2026; a pairing from before has them filled in by `refreshServer`.
    struct Pairing: Codable, Sendable, Equatable {
        let server: URL
        let key, id, name: String
        var serverName, owner: String?
    }

    struct Reply<Value: Decodable>: Decodable {
        let ok: Bool
        let message: String?
        let data: Value?
    }

    /// Calls. Eight at a time, as many as the front door runs at once; iOS would otherwise send four.
    static let session = callSession(connections: 8)
    /// The ping's own connection, so it never waits behind the calls it checks on. A phone reaches the front door over
    /// plain HTTP, by its address, where a session sends only so many requests to one server at once and queues the rest:
    /// a ping queued behind Home's calls on a slow network ran out its 4 seconds, the app took the server for away and
    /// dropped the calls in flight, the book covers among them.
    static let pingSession = callSession(connections: 1)

    private static func callSession(connections: Int) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.waitsForConnectivity = false
        configuration.httpMaximumConnectionsPerHost = connections
        return URLSession(configuration: configuration)
    }

    static func decode<Value: Decodable>(_ output: Data) throws -> Value {
        // A refusal carries no data, so it decodes whatever type was expected. Anything else is not an answer.
        guard let reply = try? JSONDecoder().decode(Reply<Value>.self, from: output) else { throw Failure.noAnswer }
        guard reply.ok else { throw Failure.refused(reply.message ?? "\(serverName) could not do that.") }
        guard let data = reply.data else { throw Failure.noAnswer }
        return data
    }

    /// A helper request for the front door's /call, with this device's key.
    static func callRequest(_ body: Data, timeout: TimeInterval) throws -> URLRequest {
        guard let pairing else { throw Failure.notPaired }
        var request = URLRequest(url: pairing.server.appending(path: "call"), timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(pairing.key)", forHTTPHeaderField: "Authorization")
        return request
    }

    /// The reply's body, or why there was none.
    static func fetch(_ request: URLRequest, on calls: URLSession = Helper.session) async throws -> Data {
        let data: Data, response: URLResponse
        do { (data, response) = try await calls.data(for: request) } catch { throw unanswered(error, request) }
        try await check(response, data)
        return data
    }

    /// Why a request got no reply at all.
    static func unanswered(_ error: any Error, _ request: URLRequest) -> any Error {
        // A screen that went away cancels its calls: that is not the server failing to answer.
        if Task.isCancelled { return CancellationError() }
        // Tailscale's DNS turned off leaves a ts.net name unknown, with the tunnel itself up.
        if let code = (error as? URLError)?.code, code == .cannotFindHost || code == .dnsLookupFailed {
            let host = request.url?.host() ?? serverName
            return Failure.refused("This \(device) can’t look up \(host). In the Tailscale app, turn on Tailscale’s DNS settings.")
        }
        return Failure.noAnswer
    }

    /// Throws unless the front door said yes. A 401 means another device removed this one: the front door names it
    /// when it knows.
    static func check(_ response: URLResponse, _ body: Data) async throws {
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200: return
        case 401:
            let by = refusal(body)?.by
            await MainActor.run { Connection.shared.removed(by: by) }
            throw Failure.notPaired
        case 403: throw Failure.otherAccount(message(body) ?? "This \(device) is signed in to Tailscale with another account.")
        case 400 ..< 500: throw Failure.refused(message(body) ?? "\(serverName) refused that.")
        case 502: throw Failure.missing
        default: throw Failure.noAnswer
        }
    }

    private struct Refusal: Decodable {
        let message, by: String?
    }

    private static func refusal(_ data: Data) -> Refusal? { try? JSONDecoder().decode(Refusal.self, from: data) }
    private static func message(_ data: Data) -> String? { refusal(data)?.message }

    /// A server from before Connect (Dec 2026): its front door has no /hello or /join, and answers 404.
    struct OldServer: Error {}

    /// One of the front door's own addresses, which need no key: /pair, /hello and /join.
    static func ask<Value: Decodable>(_ server: URL, _ method: String, _ path: String, _ body: [String: String]? = nil,
                                      timeout: TimeInterval = 20) async throws -> Value {
        var request = URLRequest(url: server.appending(path: path), timeoutInterval: timeout)
        request.httpMethod = method
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: request) } catch { throw unanswered(error, request) }
        if path == "hello" || path == "join", (response as? HTTPURLResponse)?.statusCode == 404 { throw OldServer() }
        try await check(response, data)
        return try decode(data)
    }

    /// Who the server is and its newest posters and backdrops, for Connect. `version` is nil from a server older than
    /// joining (Dec 2026), which can't connect a device by Connect.
    struct Hello: Decodable, Sendable {
        let name, owner: String
        let version: Int?
        let posters, backdrops: [String]
    }

    /// The number this device shows while it waits, and how many of each kind of device can allow it.
    struct Asking: Decodable, Sendable, Equatable, Identifiable {
        let id, number: String
        let expires: Double
        let devices: [String: Int]
    }

    /// The answer, once there is one: "waiting", "allowed" (with this device's key), "denied" (with the device that
    /// didn't allow it, when the server knows) or "expired".
    struct Answer: Decodable, Sendable {
        let state: String
        let key, id, name, by: String?
    }

    static func hello(_ server: URL, timeout: TimeInterval = 8) async throws -> Hello {
        try await ask(server, "GET", "hello", timeout: timeout)
    }

    /// Asks to connect: the devices already connected show Allow.
    static func join(_ server: URL, name: String, model: String) async throws -> Asking {
        try await ask(server, "POST", "join", ["name": name, "model": model, "kind": kind])
    }

    /// Waits up to 25 seconds on the server for the answer.
    static func answer(_ server: URL, _ id: String) async throws -> Answer {
        try await ask(server, "GET", "join/\(id)", timeout: 40)
    }

    /// It stopped waiting: the other devices stop showing the request.
    static func cancel(_ server: URL, _ id: String) async {
        let _: Answer? = try? await ask(server, "DELETE", "join/\(id)", timeout: 5)
    }

    /// The server's name and owner, kept with the pairing, as it may be renamed on a Mac. Nothing, from a helper before
    /// Dec 8, 2026, which has no `serverInfo`.
    @MainActor static func refreshServer() async {
        struct Info: Decodable { let name, owner: String }
        // Written only into the pairing it was asked for: one made meanwhile, for another server, keeps its own name.
        guard let asked = pairing, let info: Info = try? await call("serverInfo"), var kept = pairing,
              kept.server == asked.server, kept.key == asked.key,
              kept.serverName != info.name || kept.owner != info.owner else { return }
        kept.serverName = info.name
        kept.owner = info.owner
        keep(kept)
        // Only once Connection holds the key: right after a code pairing, it takes the key itself, with Welcome.
        if Connection.shared.pairing != nil { Connection.shared.paired() }
    }

    /// A `download` request the front door's /save takes: the same JSON as a call, in the address, so a background
    /// download can ask for it. Its reply comes in the Media-Manager-Reply header, then the file.
    static func saveRequest(_ fields: [String: Any]) throws -> URLRequest {
        guard let pairing else { throw Failure.notPaired }
        let body = try JSONSerialization.data(withJSONObject: fields.merging(["action": "download"]) { $1 })
        let encoded = body.base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "")
        var parts = URLComponents(url: pairing.server.appending(path: "save"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [URLQueryItem(name: "request", value: encoded)]
        var request = URLRequest(url: parts.url!)
        request.setValue("Bearer \(pairing.key)", forHTTPHeaderField: "Authorization")
        return request
    }
}
