import Foundation

/// What the screens open with, sent by the server in one reply (the helper's `screen`) and handed to the calls their
/// views make, so a whole screen fills in at the same moment rather than piece by piece. Every screen's answers are
/// asked for at launch and when the app comes back after a while, and one screen's, read anew, when it is pulled down
/// (or ⌘R on a Mac). A call whose answer is on its way waits for it; one made after it came, within two minutes, is
/// answered with it once, and later calls ask the server as before. A change made from the app (a request, a delete,
/// a place) forgets what came, so nothing shows the state before it. Before the answers are handed over, the pictures
/// the screens show first are read, for a second at most, so rows show with their posters in place; the rest are put on
/// this device's shelf (PictureShelf) to show at once when scrolled to. A server older than `screen` answers "Unknown
/// action", and the screens then ask for each answer themselves. Shared by the Mac, iPhone and iPad.
///
/// What a title's or a book's page shows comes too, so a page opens filled in rather than its scores and picture
/// arriving after it: the ratings page the server read ahead for each title in the library and on Discover's rows
/// (`abouts`, kept on this device and put where the pages look), each book's page, each owned show's episodes and
/// each movie's logo (answering their pages' calls for ten minutes), and every backdrop and logo those pages show, on
/// the shelf. In Low Data Mode, the backdrops of Discover's rows are left until a page shows one. Discover's top lists,
/// and the first books on Books' Discover once its rows come, have their pages read ahead too (`readAhead`), not in
/// Low Data Mode.
///
/// Each Discover title's sheet opens the same way: the server reads every row title's request state and seasons ahead
/// (`title`), and those come with Discover's answers. A sheet opens with them in place and still asks the server, so
/// what it shows is never older than the moment it opened.
@MainActor final class Screens {
    static let shared = Screens()
    static let all = ["home", "library", "discover", "books"]

    /// How long an answer that came in a screen's reply stands in for its own call.
    private static let lasts: TimeInterval = 120
    /// What a page asks for, answered from a screen's reply for longer, and as often as a page opens.
    private static let forPages: Set<String> = ["about", "movieLogo", "bookAbout", "episodes", "bookDetails", "chart"]
    private static let pagesLast: TimeInterval = 600
    /// What a Discover title's sheet opens with, kept apart: the sheet asks the server too, so these never answer a call.
    private static let forSheets: Set<String> = ["title"]
    private static let sheetsLast: TimeInterval = 30 * 60
    /// How long the answers wait for the pictures shown first.
    private static let picturesWait: Duration = .seconds(1)
    /// Calls that change what the screens show.
    private static let changes: Set<String> = ["request", "delete", "played", "place", "bookPlace", "setPreferences",
                                               "bookDownload", "bookGet", "bookRetry", "bookRemove", "allow", "deny",
                                               "markWatched", "leaveWatching", "setHardcover"]

    private var arrived: [String: (reply: Data, at: Date)] = [:]
    private var copies: [String: (reply: Data, at: Date)] = [:]
    private var coming: [String: Task<Void, Never>] = [:]
    private var asked = Date.distantPast
    /// The server answered "Unknown action": it is older than `screen`.
    private var unsupported = false

    /// The answer to this call from a screen's reply: waited for while it is on its way, and once after it came.
    func reply(_ action: String, _ fields: [String: Any]) async -> Data? {
        if Self.changes.contains(action) {
            arrived = [:]
            switch action {
            case "request": copies[Self.key("title", ["type": fields["type"] ?? "", "id": fields["id"] ?? 0])] = nil
            case "delete", "allow", "deny": copies = [:]
            default: break
            }
            return nil
        }
        let key = Self.key(action, fields)
        if let task = coming[key] {
            await task.value
            return arrived[key]?.reply
        }
        if Self.forPages.contains(action) {
            guard let found = arrived[key], -found.at.timeIntervalSinceNow < Self.pagesLast else { return nil }
            return found.reply
        }
        guard let found = arrived.removeValue(forKey: key), -found.at.timeIntervalSinceNow < Self.lasts else { return nil }
        return found.reply
    }

    /// Asks for these screens' answers, unless they were asked for in the last `seconds`. Returns at once: the calls
    /// the screens make wait for them.
    func begin(_ names: [String] = all, fresh: Bool = false, unlessWithin seconds: TimeInterval = 0) {
        guard !unsupported, fresh || -asked.timeIntervalSinceNow >= seconds else { return }
        asked = .now
        var actions = ["serverInfo"]
        if names.contains("home") { actions += ["library", "services", "pictures", "downloads"] }
        if names.contains("library") { actions.append("library") }
        if names.contains("discover") { actions += ["browse", "requests", "genres"] }
        if ServerParts.shared.has("books"), !Set(names).isDisjoint(with: ["home", "books"]) { actions.append("bookLibrary") }
        let keys = Set(actions.map { Self.key($0, [:]) })
        let task = Task { await fetch(names, fresh: fresh) }
        for key in keys { coming[key] = task }
        Task {
            await task.value
            for key in keys where coming[key] == task { coming[key] = nil }
        }
    }

    /// Drops every answer and the one on its way: they were another server's (a TV that connects to another).
    func forget() {
        coming.values.forEach { $0.cancel() }
        (arrived, copies, coming, asked, unsupported) = ([:], [:], [:], .distantPast, false)
    }

    /// A page's or a sheet's answer that came with a screen, at once, so it can open with it in place.
    func peek<Value: Decodable>(_ action: String, _ fields: [String: Any]) -> Value? {
        let key = Self.key(action, fields)
        let found: (reply: Data, at: Date)?, lasts: TimeInterval
        if Self.forSheets.contains(action) {
            (found, lasts) = (copies[key], Self.sheetsLast)
        } else if Self.forPages.contains(action) {
            (found, lasts) = (arrived[key], Self.pagesLast)
        } else {
            return nil
        }
        guard let found, -found.at.timeIntervalSinceNow < lasts else { return nil }
        return try? Helper.decode(found.reply)
    }

    /// Reads pages' answers ahead, four at a time, so a page opens filled in (`peek`) rather than what it shows arriving
    /// after it: the first books on Books' Discover, its top lists and genres (`bookDetails`, by `hardcover`) and
    /// Discover's top lists (`chart`, by `list`), with the first posters of each list. Not in Low Data Mode.
    func readAhead<ID: Hashable & Sendable>(_ action: String, _ field: String, _ ids: [ID]) {
        guard Self.forPages.contains(action), !Reach.shared.isFrugal else { return }
        var seen = Set<ID>()
        let wanted = ids.filter { id in
            seen.insert(id).inserted && arrived[Self.key(action, [field: id])].map { -$0.at.timeIntervalSinceNow < Self.pagesLast } != true
        }
        Task(priority: .utility) {
            for start in stride(from: 0, to: wanted.count, by: 4) {
                await withTaskGroup(of: Void.self) { group in
                    for id in wanted[start..<min(start + 4, wanted.count)] { group.addTask { await self.readAhead(action, field, id) } }
                }
            }
        }
    }

    /// The call a page read ahead is asked with, where the helper has its own: a book page read ahead leaves Goodreads to
    /// the server's sweep, so a dozen read at once don't start a dozen Goodreads reads. Kept under the page's own call.
    private static let aheadCalls = ["bookDetails": "bookDetailsAhead"]

    private func readAhead<ID: Sendable>(_ action: String, _ field: String, _ id: ID) async {
        let fields: [String: Any] = [field: id]
        guard let value: JSONValue = try? await Helper.call(Self.aheadCalls[action] ?? action, fields, timeout: 40),
              let data = try? JSONEncoder().encode(Envelope(data: value)) else { return }
        arrived[Self.key(action, fields)] = (data, .now)
        // A list's first screenful of posters, so its rows show with them.
        for picture in (value["results"]?.array ?? []).prefix(8).compactMap({ $0["picture"]?.string }) {
            await Pictures.shared.prefetch(picture)
        }
    }

    /// As `begin`, waiting until the answers came.
    func load(_ names: [String] = all, fresh: Bool = false) async {
        begin(names, fresh: fresh)
        if let task = coming[Self.key("serverInfo", [:])] { await task.value }
    }

    private func fetch(_ names: [String], fresh: Bool) async {
        let reply: ScreenReply
        do {
            reply = try await Helper.call("screen", ["names": names, "fresh": fresh], timeout: 60)
        } catch Helper.Failure.refused(let message) where message == "Unknown action." {
            unsupported = true
            return
        } catch {
            return
        }
        var answers: [String: JSONValue] = [:]
        var logos: [String] = []
        let now = Date.now
        for answer in reply.answers {
            let fields = answer.fields.mapValues(\.plain)
            guard let data = try? JSONEncoder().encode(Envelope(data: answer.data)) else { continue }
            if Self.forSheets.contains(answer.action) {
                copies[Self.key(answer.action, fields)] = (data, now)
                continue
            }
            arrived[Self.key(answer.action, fields)] = (data, now)
            answers[answer.action] = answers[answer.action] ?? answer.data
            Remembered.keep(data, answer.action, fields)
            Downloaded.shared.follow(answer.action, data)
            keepForPage(answer.action, fields, data)
            if answer.action == "movieLogo", let logo = answer.data["logo"]?.string { logos.append(logo) }
        }
        let (first, rest) = Self.pictures(answers, logos: logos)
        // Before the pictures are waited for, so a page opened in the first moments has its scores too.
        Task(priority: .utility) { await readAhead(answers) }
        await waitFor(first)
        readAhead("chart", "list", (answers["browse"]?["charts"]?.array ?? []).compactMap { $0["id"]?.string })
        Task(priority: .utility) {
            // A few at a time, so pictures on show don't wait behind them.
            await withTaskGroup(of: Void.self) { group in
                for (index, id) in rest.enumerated() {
                    if index >= 4 { await group.next() }
                    group.addTask { await Pictures.shared.prefetch(id) }
                }
            }
        }
    }

    /// Puts what a page shows where it looks first, so it opens with it in place.
    private func keepForPage(_ action: String, _ fields: [String: Any], _ data: Data) {
        switch action {
        case "about":
            if let type = fields["type"] as? String, let id = fields["id"] as? Int, let about: TitleAbout = try? Helper.decode(data) {
                Abouts.shared.keep(about, type: type, id: id)
            }
        case "bookAbout":
            if let id = fields["id"] as? String, let about: BookAbout = try? Helper.decode(data) { BookAbouts.shared.keep(about, for: id) }
        case "movieLogo":
            if let tmdb = fields["tmdb"] as? Int, let reply: LogoReply = try? Helper.decode(data) {
                #if os(macOS)
                MovieLogos.shared.keep(reply.logo, for: tmdb)
                #else
                Store.shared.keepLogo(reply.logo, for: tmdb)
                #endif
            }
        case "episodes":
            #if !os(macOS)
            if let tvdb = fields["tvdb"] as? Int, let list: Episodes = try? Helper.decode(data) { Store.shared.keepEpisodes(list, for: tvdb) }
            #endif
        default:
            break
        }
    }

    /// The ratings page the server read ahead for each title in the library and on Discover's rows (`abouts`), kept on
    /// this device and put where the pages look, so a title's page opens with its scores in place. Only those not kept
    /// in the last day are asked for, a hundred at a time. A server older than `abouts` leaves each page to its own.
    private func readAhead(_ answers: [String: JSONValue]) async {
        var titles: [(type: String, id: Int)] = []
        let number = { (item: JSONValue, name: String) in item[name]?.number.map { Int($0) } }
        if let library = answers["library"] {
            titles += (library["movies"]?.array ?? []).compactMap { number($0, "tmdbId").map { ("movie", $0) } }
            titles += (library["shows"]?.array ?? []).compactMap { number($0, "tmdbId").map { ("tv", $0) } }
        }
        if let browse = answers["browse"] {
            let rows = ["featured", "trending", "coming", "movies", "shows"].flatMap { browse[$0]?.array ?? [] }
                + (browse["because"]?.array ?? []).flatMap { $0["results"]?.array ?? [] }
            titles += rows.compactMap { item in item["type"]?.string.flatMap { type in number(item, "id").map { (type, $0) } } }
        }
        var seen = Set<String>()
        let wanted = titles.filter { title in
            ["movie", "tv"].contains(title.type) && title.id > 0 && seen.insert("\(title.type) \(title.id)").inserted
                && (Remembered.age("about", ["type": title.type, "id": title.id]) ?? .infinity) > 24 * 3600
        }
        for start in stride(from: 0, to: wanted.count, by: 100) {
            let some = wanted[start..<min(start + 100, wanted.count)].map { [$0.type, $0.id] as [Any] }
            guard let reply: AboutsReply = try? await Helper.call("abouts", ["titles": some], timeout: 30) else { return }
            for found in reply.abouts {
                guard let data = try? JSONEncoder().encode(Envelope(data: found.about)) else { continue }
                Remembered.keep(data, "about", ["type": found.type, "id": found.id])
                if let about: TitleAbout = try? Helper.decode(data) { Abouts.shared.keep(about, type: found.type, id: found.id) }
            }
        }
    }

    /// Until these pictures are loaded, or a second has gone. They carry on loading after that.
    private func waitFor(_ ids: [String]) async {
        guard !ids.isEmpty else { return }
        let loads = ids.map { id in Task { await Pictures.shared.load(id) } }
        let gate = Gate()
        await withCheckedContinuation { continuation in
            gate.waiting = continuation
            Task { for load in loads { await load.value }; gate.open() }
            Task { try? await Task.sleep(for: Self.picturesWait); gate.open() }
        }
    }

    /// Lets the first of two things through.
    private final class Gate {
        var waiting: CheckedContinuation<Void, Never>?
        func open() {
            waiting?.resume()
            waiting = nil
        }
    }

    /// The pictures the screens show first (Discover's big pictures and first posters, Home's Continue Watching, the
    /// first books), then the rest of their rows' posters and the pictures their titles' pages open on: each library
    /// title's backdrop and logo, then the backdrops of Discover's rows. Each as the screens name it.
    private static func pictures(_ answers: [String: JSONValue], logos: [String]) -> (first: [String], rest: [String]) {
        var first: [String] = [], rest: [String] = [], pages: [String] = []
        let poster = { (item: JSONValue) in item["picture"]?.string }
        let wide = { (item: JSONValue) in item["backdrop"]?.string.map { "wide:" + $0 } }
        if let browse = answers["browse"] {
            first += (browse["featured"]?.array ?? []).compactMap(wide)
            for (index, row) in ["trending", "movies", "shows"].enumerated() {
                let posters = (browse[row]?.array ?? []).compactMap(poster)
                first += index == 0 ? posters.prefix(6) : []
                rest += index == 0 ? posters.dropFirst(6) : posters[...]
            }
            rest += (browse["coming"]?.array ?? []).compactMap { wide($0) ?? poster($0) }
            rest += (browse["because"]?.array ?? []).flatMap { ($0["results"]?.array ?? []).compactMap(poster) }
            rest += (browse["charts"]?.array ?? []).flatMap { ($0["pictures"]?.array ?? []).compactMap(\.string) }
            rest += (browse["services"]?.array ?? []).compactMap(poster)
            if !Reach.shared.isFrugal {
                let rows = ["featured", "trending", "coming", "movies", "shows"].flatMap { browse[$0]?.array ?? [] }
                    + (browse["because"]?.array ?? []).flatMap { $0["results"]?.array ?? [] }
                pages += rows.compactMap(wide)
            }
        }
        if let requests = answers["requests"] {
            let posters = ((requests["requests"]?.array ?? []) + (requests["looking"]?.array ?? [])).compactMap(poster)
            first += posters.prefix(6)
            rest += posters.dropFirst(6)
        }
        if let library = answers["library"] {
            let movies = library["movies"]?.array ?? []
            // Continue Watching: part way through and not finished.
            first += movies.filter { ($0["viewing"]?["position"]?.number ?? 0) > 0 && $0["viewing"]?["played"]?.bool != true }
                .compactMap(wide)
            rest += (movies + (library["shows"]?.array ?? [])).compactMap(poster)
            // Before Discover's: the library's pages are the ones opened most.
            let shows = library["shows"]?.array ?? []
            pages.insert(contentsOf: (movies + shows).compactMap(wide) + logos + shows.compactMap { $0["logo"]?.string }, at: 0)
        }
        if let books = answers["bookLibrary"]?["books"]?.array?.compactMap(poster) {
            first += books.prefix(9)
            rest += books.dropFirst(9)
        }
        var seen = Set<String>()
        let once = { (ids: [String]) in ids.filter { seen.insert($0).inserted } }
        return (once(first), once(rest + pages))
    }

    /// A call by its action and fields, whatever their order: "about?id=19&type=movie".
    static func key(_ action: String, _ fields: [String: Any]) -> String {
        action + "?" + fields.keys.sorted().map { name in
            let value = fields[name]
            let text = switch value {
            case let flag as Bool: flag ? "true" : "false"
            case let number as Int: String(number)
            case let number as Double where number == number.rounded(): String(Int(number))
            case let other?: "\(other)"
            case nil: ""
            }
            return "\(name)=\(text)"
        }.joined(separator: "&")
    }

}

/// The helper's `screen` reply: each answer with the call it answers.
private nonisolated struct ScreenReply: Decodable {
    struct Answer: Decodable {
        let action: String
        let fields: [String: JSONValue]
        let data: JSONValue
    }

    let answers: [Answer]
}

/// The helper's `abouts`: each title's ratings page, as its `about` gives it.
private nonisolated struct AboutsReply: Decodable {
    struct Found: Decodable {
        let type: String
        let id: Int
        let about: JSONValue
    }

    let abouts: [Found]
}

private nonisolated struct LogoReply: Decodable { let logo: String? }

/// An answer as its own call's reply comes.
private nonisolated struct Envelope: Encodable {
    var ok = true
    let data: JSONValue
}

/// Any JSON, kept as it came, to hand on as another call's reply.
nonisolated enum JSONValue: Codable, Sendable {
    case null, bool(Bool), int(Int), double(Double), string(String), array([JSONValue]), object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Int.self) { self = .int(value) }
        else if let value = try? container.decode(Double.self) { self = .double(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([JSONValue].self) { self = .array(value) }
        else { self = .object(try container.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    subscript(key: String) -> JSONValue? { if case .object(let object) = self { object[key] } else { nil } }
    var array: [JSONValue]? { if case .array(let array) = self { array } else { nil } }
    var string: String? { if case .string(let string) = self { string } else { nil } }
    var bool: Bool? { if case .bool(let bool) = self { bool } else { nil } }
    var number: Double? {
        switch self {
        case .int(let value): Double(value)
        case .double(let value): value
        default: nil
        }
    }

    /// As a call's fields hold it.
    var plain: Any {
        switch self {
        case .null: NSNull()
        case .bool(let value): value
        case .int(let value): value
        case .double(let value): value
        case .string(let value): value
        case .array(let value): value.map(\.plain)
        case .object(let value): value.mapValues(\.plain)
        }
    }
}
