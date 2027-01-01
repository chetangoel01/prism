import CryptoKit
import Foundation
import os
import Security

/// A Tailscale login as the screens say it: "person", not "person@github".
nonisolated func person(_ login: String) -> String { login.hasSuffix("@github") ? String(login.dropLast(7)) : login }

/// The calls to the helper, and the front door's HTTP, which the iPhone and iPad always use, and a Mac once it has
/// connected with Connect: a call or a download with this device's own key, and the addresses that need no key (/hello,
/// /join, /pair). Each app keeps the pairing itself (`pairing`, `keep`), names itself (`device`, `kind`), sends a call its
/// own way (`send`) and says what a refused key means (`Connection.shared.removed(by:)`).
nonisolated extension Helper {
    /// Where the front door is and this device's key, kept in the Keychain. Nothing about the server is built in. Its
    /// name and owner came with Connect from Dec 8, 2026; a pairing from before has them filled in by `refreshServer`.
    struct Pairing: Codable, Sendable, Equatable {
        let server: URL
        let key, id, name: String
        var serverName, owner: String?
        /// On the home network, the server's certificate as this TV pinned it (`Pins`).
        var pin: String? = nil
    }

    /// A server's door for TVs, iPhones and iPads on the home network (frontdoor.py --lan-port): HTTPS with the
    /// server's own certificate, which no authority signed. A TV trusts the certificate it sees the first time it
    /// reaches the server, keeps it with its pairing, and refuses any other after, as ssh trusts a host's key; the
    /// number matched on another device is what lets the TV in. Every other server's certificate is checked as usual.
    nonisolated final class Pins: NSObject, URLSessionDelegate, Sendable {
        static let shared = Pins()
        /// The certificate each server showed before this device connected to it, by origin; the pairing keeps it after.
        /// `renewing`: the servers this device disconnected from, whose next certificate is taken as it is then.
        private nonisolated struct Seen: Sendable { var pins: [String: String] = [:], renewing: Set<String> = [] }
        private let seen = OSAllocatedUnfairLock<Seen>(initialState: Seen())
        /// The origins that showed another certificate than the pinned one, for what the app says.
        private let refused = OSAllocatedUnfairLock<Set<String>>(initialState: [])

        /// HTTPS to an address, never a name, as no authority vouches for the certificate.
        static func applies(_ url: URL) -> Bool { url.scheme == "https" && isAddress(url.host() ?? "") }

        static func isAddress(_ host: String) -> Bool {
            host.contains(":") || host.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt8($0) }.count == 4
        }

        private static func origin(_ host: String, _ port: Int) -> String { "\(host.trimmingCharacters(in: ["[", "]"])):\(port)" }
        private static func origin(_ url: URL) -> String { origin(url.host() ?? "", url.port ?? 443) }

        /// The certificate this device saw at that server, for its pairing.
        func seen(_ server: URL) -> String? { seen.withLock { $0.pins[Self.origin(server)] } }

        /// Disconnected: the next certificate the server shows is taken as it is then, as when it was new (it may have been
        /// set up again). Until then the pinned one stays, as a connection kept open from before shows none to check.
        func forget(_ server: URL, pin: String?) {
            let origin = Self.origin(server)
            seen.withLock { kept in
                if let pin { kept.pins[origin] = pin }
                kept.renewing.insert(origin)
            }
        }

        /// Whether that server last showed a certificate other than the one pinned.
        func wasRefused(_ server: URL) -> Bool { refused.withLock { $0.contains(Self.origin(server)) } }

        func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async
            -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            let space = challenge.protectionSpace
            guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = space.serverTrust,
                  Self.isAddress(space.host) else { return (.performDefaultHandling, nil) }
            guard let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first else {
                return (.cancelAuthenticationChallenge, nil)
            }
            let pin = SHA256.hash(data: SecCertificateCopyData(leaf) as Data).map { String(format: "%02x", $0) }.joined()
            let origin = Self.origin(space.host, space.port)
            let pinned = Helper.pairing.flatMap { Self.origin($0.server) == origin ? $0.pin : nil }
            let expected = pinned ?? seen.withLock { kept in
                let renewing = kept.renewing.remove(origin) != nil     // Only the first certificate after Disconnect.
                if renewing || kept.pins[origin] == nil { kept.pins[origin] = pin }
                return kept.pins[origin]
            }
            let isPinned = expected == pin
            refused.withLock { kept in
                if isPinned { kept.remove(origin) } else { kept.insert(origin) }
                return
            }
            return isPinned ? (.useCredential, URLCredential(trust: trust)) : (.cancelAuthenticationChallenge, nil)
        }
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
        return URLSession(configuration: configuration, delegate: Pins.shared, delegateQueue: nil)
    }

    /// What a page on show asks for. The server going away meanwhile, the page waits under the offline screen and fills in
    /// once it is back. Any other call fails then: the stores ask again by themselves, and Settings says why.
    private static let forPages: Set<String> = [
        "about", "episode", "movieLogo", "browse", "genres", "chart", "explore", "person", "search", "title", "copies", "bookAbout", "books",
        "bookBrowse", "bookChart", "bookDetails", "bookGenre", "bookFind", "bookReleases", "bookReviews", "goodreadsReviews",
        "bookSearch", "downloadInfo", "files",
    ]
    /// Every call that only reads, and so can be asked again after a connection that dropped for a moment. One that changes
    /// or starts something never is, as it may have been done.
    private static let reads = forPages.union([
        "screen", "abouts", "bookDetailsAhead", "library", "bookLibrary", "episodes", "episodeStill", "requests", "downloads",
        "pictures", "joining", "services", "settings", "vpn", "serverInfo", "devices", "preferences", "deletePlan", "bookSyncPlace",
        "bookSyncState", "videoPicture", "checkSite", "quality",
    ])

    @MainActor static func call<Value: Decodable>(_ action: String, _ fields: [String: Any] = [:],
                                                  timeout: TimeInterval = 25) async throws -> Value {
        // What a screen opens with comes in one reply, for all its calls at once.
        // One that doesn't decode is asked for again, so the screen still fills in.
        if action != "screen", Reach.shared.isOnline, let ready = await Screens.shared.reply(action, fields),
           let value: Value = try? decode(ready) { return value }
        let body = try JSONSerialization.data(withJSONObject: fields.merging(["action": action]) { $1 })
        let output: Data
        do {
            output = try await answer(action, body, timeout: timeout)
        } catch Failure.noAnswer {
            // What was last read, if it is kept.
            if let kept = Remembered.reply(action, fields) { return try decode(kept) }
            guard forPages.contains(action), try await Reach.shared.cameBack() else { throw Failure.noAnswer }
            return try await call(action, fields, timeout: timeout)
        }
        // What a question lists before something is deleted is read whole or not at all.
        let value: Value = try decode(output, whole: action == "deletePlan")
        Remembered.keep(output, action, fields)
        Downloaded.shared.follow(action, output)
        return value
    }

    /// The reply's bytes. Offline only the ping goes to the server, and the rest fail at once. A read the connection
    /// dropped is asked for once more, if the server turns out to be there; not one that ran out its time.
    @MainActor private static func answer(_ action: String, _ body: Data, timeout: TimeInterval, isAgain: Bool = false) async throws -> Data {
        guard action == "ping" || Reach.shared.isOnline else { throw Failure.noAnswer }
        let asked = Date.now
        do {
            let output = try await action == "ping" ? send(body, timeout: timeout, ping: true)
                : untilAway { try await send(body, timeout: timeout) }
            Reach.shared.answered()
            return output
        } catch Failure.noAnswer {
            Reach.shared.unanswered(action, asked: asked)
            guard !isAgain, reads.contains(action), -asked.timeIntervalSinceNow < timeout - 1, await Reach.shared.isThere() else {
                throw Failure.noAnswer
            }
            return try await answer(action, body, timeout: timeout, isAgain: true)
        } catch Failure.notPaired {
            throw Failure.notPaired     // It has no key, or another device took it away (Connection.removed).
        } catch let error as Failure {
            Reach.shared.answered()
            throw error
        }
    }

    /// The reply, or no answer as soon as the server is found to be away, not at the end of a long timeout.
    @MainActor private static func untilAway(_ send: @escaping @Sendable () async throws -> Data) async throws -> Data {
        try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask { try await send() }
            group.addTask { try await away() }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }

    @MainActor private static func away() async throws -> Data {
        while Reach.shared.isOnline { try await Task.sleep(for: .milliseconds(500)) }
        throw Failure.noAnswer
    }

    /// What a reply carries. An app and a server of different ages can disagree about a title: one that this app can't
    /// read is left out, and the rest still shows, unless it has to be `whole`. A list that loses all it had, a reply left
    /// with nothing, or more than twenty left out, isn't an odd title but a server this app doesn't fit, and the failure
    /// says so.
    static func decode<Value: Decodable>(_ output: Data, whole: Bool = false) throws -> Value {
        var output = output
        var shortened: Set<String> = []
        for _ in 0 ... 20 {
            do {
                // A refusal carries no data, so it decodes whatever type was expected.
                let reply = try JSONDecoder().decode(Reply<Value>.self, from: output)
                guard reply.ok else { throw Failure.refused(reply.message ?? "\(serverName) could not do that.") }
                guard let data = reply.data else { throw Failure.noAnswer }
                return data
            } catch let error as DecodingError {
                // What isn't a reply at all is not an answer.
                guard let reply = try? JSONSerialization.jsonObject(with: output) as? [String: Any], reply["ok"] is Bool else {
                    throw Failure.noAnswer
                }
                replyLog.error("Can’t read a reply: \(String(describing: error), privacy: .public)")
                guard !whole, let rest = leavingOut(place(of: error)[...], of: reply, shortened: &shortened), hasItems(rest) else {
                    throw Failure.unreadable
                }
                output = try JSONSerialization.data(withJSONObject: rest)
            }
        }
        throw Failure.unreadable
    }

    private static let replyLog = Logger(subsystem: AppID.name, category: "replies")

    /// Where in a reply something couldn't be read.
    private static func place(of error: DecodingError) -> [any CodingKey] {
        switch error {
        case .keyNotFound(_, let context), .valueNotFound(_, let context), .typeMismatch(_, let context), .dataCorrupted(let context):
            context.codingPath
        @unknown default: []
        }
    }

    /// The reply without what can't be read: the item of the innermost list around it, so that an odd request takes only
    /// itself out of its title's page. Nil where it's in no list, or is the last of one that has lost others (`shortened`,
    /// by where they are). A list that only ever held the one is left empty: the only show takes no movie with it.
    private static func leavingOut(_ place: ArraySlice<any CodingKey>, of reply: Any, at path: String = "",
                                   shortened: inout Set<String>) -> Any? {
        guard let key = place.first else { return nil }
        let rest = place.dropFirst(), below = path + "/" + key.stringValue
        if var items = reply as? [Any], let index = key.intValue, items.indices.contains(index) {
            if let item = leavingOut(rest, of: items[index], at: below, shortened: &shortened) {
                items[index] = item
            } else {
                guard items.count > 1 || !shortened.contains(path) else { return nil }
                items.remove(at: index)
                shortened.insert(path)
            }
            return items
        }
        guard var fields = reply as? [String: Any], let value = fields[key.stringValue],
              let field = leavingOut(rest, of: value, at: below, shortened: &shortened) else { return nil }
        fields[key.stringValue] = field
        return fields
    }

    /// Whether a list anywhere in it still holds a title, a download or the like.
    private static func hasItems(_ reply: Any) -> Bool {
        if let items = reply as? [Any] { return items.contains { $0 is [String: Any] } }
        return (reply as? [String: Any])?.values.contains(where: hasItems) ?? false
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
        if let url = request.url, Pins.applies(url), Pins.shared.wasRefused(url) {
            return Failure.refused("This isn’t the server this \(device) connected to. If \(serverName) was set up again, "
                + "choose Disconnect in Settings, then connect again.")
        }
        // Tailscale's DNS turned off leaves a ts.net name unknown, with the tunnel itself up. A public address is looked
        // up as any other.
        if let code = (error as? URLError)?.code, code == .cannotFindHost || code == .dnsLookupFailed,
           let url = request.url, needsTailscale(url) {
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

    /// Whether this device reaches the server at this address through Tailscale: the tailnet address, or the ts.net name
    /// as serve has it, on 443. Any other is the server's public door (frontdoor.py --public-port), which needs no
    /// Tailscale: its ts.net name on another port, where Tailscale Funnel has it on the internet, or a name of the owner's.
    /// Nor does the server's door on the home network (`isHome`). The stand-in on 127.0.0.1 is taken for the tailnet's in
    /// plain http, as the screen tests show it, "tailscale:off" too, and for the home network's in https.
    static func needsTailscale(_ url: URL) -> Bool {
        guard let host = url.host()?.lowercased() else { return false }
        if host == "127.0.0.1" { return url.scheme == "http" }
        if host.hasSuffix(".ts.net") { return url.port == nil || url.port == 443 }
        let octets = host.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt8($0) }
        return octets.count == 4 && octets[0] == 100 && (64 ... 127).contains(octets[1])
    }

    /// Whether this address is the server's door on the home network (frontdoor.py --lan-port): https to an address, its
    /// certificate pinned (`Pins`). It answers only there, not away from home.
    static func isHome(_ url: URL) -> Bool { Pins.applies(url) }

    /// The header that shows, at the public door, that a request is the one device's that asked to connect.
    static let ticketHeader = "Prism-Ticket"

    /// One of the front door's own addresses, which need no key: /pair, /hello and /join.
    static func ask<Value: Decodable>(_ server: URL, _ method: String, _ path: String, _ body: [String: String]? = nil,
                                      headers: [String: String] = [:], timeout: TimeInterval = 20) async throws -> Value {
        var request = URLRequest(url: server.appending(path: path), timeoutInterval: timeout)
        request.httpMethod = method
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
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
        let name: String
        /// Whose Tailscale the server is on. The door on the home network leaves it out.
        let owner: String?
        let version: Int?
        /// The kinds of device that may ask to connect; servers before the Apple TV app don't say.
        let kinds: [String]?
        let posters, backdrops: [String]
        /// "public" from the server's public door, reached over the internet without Tailscale, which shows no posters;
        /// "home" from its door on the home network (frontdoor.py --lan-port).
        var door: String? = nil

        var isPublic: Bool { door == "public" }
        var isHome: Bool { door == "home" }
    }

    /// The number this device shows while it waits, and how many of each kind of device can allow it.
    struct Asking: Decodable, Sendable, Equatable, Identifiable {
        let id, number: String
        let expires: Double
        let devices: [String: Int]
        /// At the public door, what shows that the one waiting on the answer, or calling it off, is this device.
        var ticket: String? = nil

        var headers: [String: String] { ticket.map { [ticketHeader: $0] } ?? [:] }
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
    static func answer(_ server: URL, _ asking: Asking) async throws -> Answer {
        try await ask(server, "GET", "join/\(asking.id)", headers: asking.headers, timeout: 40)
    }

    /// It stopped waiting: the other devices stop showing the request.
    static func cancel(_ server: URL, _ asking: Asking) async {
        let _: Answer? = try? await ask(server, "DELETE", "join/\(asking.id)", headers: asking.headers, timeout: 5)
    }

    /// The server's name and owner, kept with the pairing, as it may be renamed on a Mac. Nothing, from a helper before
    /// Dec 8, 2026, which has no `serverInfo`.
    @MainActor static func refreshServer() async {
        struct Info: Decodable { let name: String; let owner: String? }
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

    /// The front door is told this device is done with a download (it has it, or stopped it), so the copy it keeps of
    /// it goes and its making stops. Nothing without a pairing (a Mac over ssh keeps nothing there). Never throws: a
    /// copy not forgotten goes by itself after two days, and a front door before Dec 12, 2026 keeps none.
    static func forgetSave(_ fields: [String: Any]) {
        guard var request = try? saveRequest(fields) else { return }
        request.httpMethod = "DELETE"
        request.timeoutInterval = 20
        let asked = request
        Task.detached { _ = try? await session.data(for: asked) }
    }

    /// A `download` request the front door's /save takes: the same JSON as a call, in the address, so a background
    /// download can ask for it. Its reply comes in the Media-Manager-Reply header, then the file. The front door keeps
    /// what it makes, so the same request asked again with `Range: bytes=N-` and `If-Range: <its ETag>` gets the rest.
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
