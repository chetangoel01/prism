import Foundation

/// How the person likes things played, read and shown, kept on the server (the helper's `preferences`), so the iPhone,
/// the iPad, the Macs and the Apple TV use the same: Settings marks them All Devices. A copy is kept on the device, so
/// they hold offline and show at once. A change is sent at once; offline it waits, and goes when the server answers
/// again, the last one to arrive winning key by key. A show's remembered audio and subtitles go show by show, so two
/// devices remembering different shows keep both.
@Observable final class Preferences {
    static let shared = Preferences()

    /// A show's remembered audio and subtitles, as Jellyfin names their languages ("off" for no subtitles).
    nonisolated struct Picks: Codable, Equatable {
        var audio: String?
        var subtitles: String?
    }

    /// The helper's `preferences` reply. A key it lacks keeps its default.
    nonisolated struct Values: Codable, Equatable {
        var audioLanguage = "original"
        /// "automatic", "always" or "off".
        var subtitles = "automatic"
        var subtitleLanguage = "eng"
        var playNextEpisode = true
        /// Intros and recaps.
        var skipIntros = false
        /// By Jellyfin's ID for the show.
        var tracks: [String: Picks] = [:]
        var readerTheme = "automatic"
        var readerTypeface = "Original"
        var readerZoom = 1.0
        var readerScrolls = false
        /// How pages turn when not scrolling: "slide" with the finger, or "none", at once.
        var readerPageTurn = "slide"
        var bookSpeed = 1.0
        var skipBack = 15
        var skipForward = 30
        /// Discover's streaming services the person has, by their IDs.
        var services: [Int] = []
        var hideOnServices = false
        var ratings = ["imdb": true, "rottenTomatoes": true, "letterboxd": true, "hardcover": true]
        /// "all", "latest" or "first".
        var showSeasons = "all"
        /// Keep Audiobooks in Step: with KOReader sync, listening moves the reading place, and reading the audiobook's.
        var keepInStep = true
        var version = 0

        init() {}

        init(from decoder: any Decoder) throws {
            let kept = try decoder.container(keyedBy: CodingKeys.self)
            func value<Value: Decodable>(_ key: CodingKeys, _ fallback: Value) -> Value {
                (try? kept.decodeIfPresent(Value.self, forKey: key)) ?? fallback
            }
            let defaults = Values()
            audioLanguage = value(.audioLanguage, defaults.audioLanguage)
            subtitles = value(.subtitles, defaults.subtitles)
            subtitleLanguage = value(.subtitleLanguage, defaults.subtitleLanguage)
            playNextEpisode = value(.playNextEpisode, defaults.playNextEpisode)
            skipIntros = value(.skipIntros, defaults.skipIntros)
            tracks = value(.tracks, defaults.tracks)
            readerTheme = value(.readerTheme, defaults.readerTheme)
            readerTypeface = value(.readerTypeface, defaults.readerTypeface)
            readerZoom = value(.readerZoom, defaults.readerZoom)
            readerScrolls = value(.readerScrolls, defaults.readerScrolls)
            readerPageTurn = value(.readerPageTurn, defaults.readerPageTurn)
            bookSpeed = value(.bookSpeed, defaults.bookSpeed)
            skipBack = value(.skipBack, defaults.skipBack)
            skipForward = value(.skipForward, defaults.skipForward)
            services = value(.services, defaults.services)
            hideOnServices = value(.hideOnServices, defaults.hideOnServices)
            ratings = defaults.ratings.merging(value(.ratings, [:])) { $1 }
            showSeasons = value(.showSeasons, defaults.showSeasons)
            keepInStep = value(.keepInStep, defaults.keepInStep)
            version = value(.version, 0)
        }
    }

    /// ISO 639-2/B, as Jellyfin names a stream's language, in the order Settings lists them: by name.
    nonisolated static let languages = ["eng", "hin", "spa", "fre", "ger", "ita", "jpn", "kor", "por", "chi", "rus", "ara", "tam", "tel",
                            "nor", "swe", "dan", "dut", "pol", "tur", "tha"].sorted { languageName($0) < languageName($1) }
    nonisolated static let typefaces = ["Original", "Athelas", "Charter", "Georgia", "Iowan", "Palatino", "San Francisco", "Seravek",
                            "Times New Roman"]
    nonisolated static let skips = [10, 15, 30, 45, 60]
    nonisolated static let speeds = [0.75, 1, 1.25, 1.5, 1.75, 2]

    private static let tag = /[A-Za-z]{2,3}(-[A-Za-z0-9]{1,8})?/
    #if os(macOS)
    /// In a test run (the stand-in for the server, or a picture's words, which tests/screens.py also gives a run on the
    /// real server), nothing is kept or migrated: the test app shares the installed app's defaults, and a picture
    /// mustn't send them up.
    private static let isKept = ["MEDIA_MANAGER_SSH", "MEDIA_MANAGER_STATE"].allSatisfy { ProcessInfo.processInfo.environment[$0] == nil }
    #else
    /// Always: test runs are in a simulator, with defaults of its own.
    private static let isKept = true
    #endif

    nonisolated static func languageName(_ code: String) -> String {
        code == "original" ? "Original" : Locale.current.localizedString(forLanguageCode: code) ?? code
    }

    /// What every screen shows: the server's, with the changes it hasn't confirmed yet on top.
    private(set) var values: Values
    /// What Discover leaves out, as the server has it, which leaves it out itself: the person's services while they
    /// hide what is on them. Discover reads its rows again when this changes.
    private(set) var hidden: [Int] = []
    /// Keys changed here that the server hasn't confirmed, and shows remembered (or forgotten, nil) here.
    @ObservationIgnored private var pending: Set<String>
    @ObservationIgnored private var pendingTracks: [String: Picks?]
    @ObservationIgnored private var isSending = false

    private init() {
        let kept = UserDefaults.standard
        guard Self.isKept else {
            (values, pending, pendingTracks) = (Values(), [], [:])
            return
        }
        values = kept.data(forKey: "preferences").flatMap { try? JSONDecoder().decode(Values.self, from: $0) } ?? Legacy.values()
        pending = Set(kept.stringArray(forKey: "preferences.pending") ?? [])
        pendingTracks = kept.data(forKey: "preferences.pendingTracks")
            .flatMap { try? JSONDecoder().decode([String: Picks?].self, from: $0) } ?? [:]
        hidden = values.hideOnServices ? values.services : []
    }

    // MARK: Changing

    /// Changes them here at once, and on the server as soon as it answers.
    func change(_ edit: (inout Values) -> Void) {
        var new = values
        edit(&new)
        let (old, now) = (Self.fields(values), Self.fields(new))
        pending.formUnion(now.keys.filter { $0 != "tracks" && $0 != "version" && !Self.same(old[$0], now[$0]) })
        values = new
        keep()
        Task { await send() }
    }

    /// The audio and subtitles picked in a show, merged into what is remembered for it.
    func remember(_ picks: Picks, for show: String) {
        // Only what the helper takes, as "eng", "en-US" or "off": one it refuses would take the others with it.
        func taken(_ tag: String?) -> String? { tag.flatMap { $0 == "off" || $0.wholeMatch(of: Self.tag) != nil ? $0 : nil } }
        var merged = values.tracks[show] ?? Picks()
        if let audio = taken(picks.audio?.replacing("_", with: "-")), audio != "off" { merged.audio = audio }
        if let subtitles = taken(picks.subtitles?.replacing("_", with: "-")) { merged.subtitles = subtitles }
        guard merged != values.tracks[show] else { return }
        values.tracks[show] = merged
        pendingTracks[show] = .some(merged)
        keep()
        Task { await send() }
    }

    func forget(_ shows: [String]) {
        for show in shows {
            values.tracks[show] = nil
            pendingTracks[show] = .some(nil)
        }
        keep()
        Task { await send() }
    }

    // MARK: Reading and sending

    /// The server's, read at launch, when the app comes to the front, when Settings opens and when the server answers
    /// again; then what changed here meanwhile is sent.
    func load() async {
        guard let read: Values = try? await Helper.call("preferences") else { return }
        if Self.isKept, !UserDefaults.standard.bool(forKey: "preferences.migrated") { migrate(to: read) }
        apply(read)
        await send()
    }

    private func send() async {
        guard !isSending, Reach.shared.isOnline, !pending.isEmpty || !pendingTracks.isEmpty else { return }
        isSending = true
        defer { isSending = false }
        let (keys, tracks, sent) = (pending, pendingTracks, Self.fields(values))
        var changes = sent.filter { keys.contains($0.key) }
        if !tracks.isEmpty { changes["tracks"] = tracks.mapValues { picks -> Any in picks.map { Self.fields($0) } ?? NSNull() } }
        do {
            let read: Values = try await Helper.call("setPreferences", ["changes": changes])
            // A change made again while this one was on its way is still to send.
            let now = Self.fields(values)
            pending.subtract(keys.filter { Self.same(sent[$0], now[$0]) })
            for (show, picks) in tracks where pendingTracks[show] == picks { pendingTracks[show] = nil }
            apply(read)
        } catch Helper.Failure.noAnswer {
            return     // Sent when the server answers again.
        } catch {
            // Refused: a value this helper doesn't take, or a helper older than preferences. Sending it again won't help.
            (pending, pendingTracks) = ([], [:])
            keep()
            return
        }
        if !pending.isEmpty || !pendingTracks.isEmpty { Task { await send() } }
    }

    /// The server's values, with what hasn't reached it yet on top.
    private func apply(_ read: Values) {
        let hidden = read.hideOnServices ? read.services : []
        if hidden != self.hidden { self.hidden = hidden }
        var fields = Self.fields(read)
        let mine = Self.fields(values)
        for key in pending { fields[key] = mine[key] }
        guard var merged = Self.values(fields) else { return }
        for (show, picks) in pendingTracks { merged.tracks[show] = picks }
        if merged != values { values = merged }
        keep()
    }

    private func keep() {
        guard Self.isKept else { return }
        let kept = UserDefaults.standard
        kept.set(try? JSONEncoder().encode(values), forKey: "preferences")
        kept.set(Array(pending), forKey: "preferences.pending")
        kept.set(try? JSONEncoder().encode(pendingTracks), forKey: "preferences.pendingTracks")
    }

    /// Once, at the first reply: what the device kept for itself before they were the server's goes up, where the server
    /// has nothing of its own: a value still at its default, or a show it remembers nothing for.
    private func migrate(to read: Values) {
        let (legacy, defaults, server) = (Legacy.values(), Self.fields(Values()), Self.fields(read))
        let local = Self.fields(legacy)
        for key in Legacy.keys where !Self.same(local[key], defaults[key]) && Self.same(server[key], defaults[key]) {
            pending.insert(key)
            values = Self.values(Self.fields(values).merging([key: local[key] as Any]) { $1 }) ?? values
        }
        for (show, picks) in legacy.tracks where read.tracks[show] == nil { pendingTracks[show] = .some(picks) }
        UserDefaults.standard.set(true, forKey: "preferences.migrated")
        keep()     // Pending is kept, so what migrates goes up even if this launch can't send it.
    }

    // MARK: As JSON

    /// The seasons a show's request starts with ticked (Settings' Discover): all it can ask for, the latest or the first.
    static func startingSeasons(_ requestable: Set<Int>) -> Set<Int> {
        let numbered = requestable.filter { $0 > 0 }     // Not the specials, season 0.
        switch shared.values.showSeasons {
        case "latest": return numbered.max().map { [$0] } ?? requestable
        case "first": return numbered.min().map { [$0] } ?? requestable
        default: return requestable
        }
    }

    private static func fields<Value: Encodable>(_ value: Value) -> [String: Any] {
        (try? JSONEncoder().encode(value)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }

    private static func values(_ fields: [String: Any]) -> Values? {
        (try? JSONSerialization.data(withJSONObject: fields)).flatMap { try? JSONDecoder().decode(Values.self, from: $0) }
    }

    private static func same(_ one: Any?, _ other: Any?) -> Bool {
        switch (one, other) {
        case (nil, nil): true
        case let (one as NSObject, other as NSObject): one.isEqual(other)
        default: false
        }
    }
}

/// What the device kept for itself before the preferences were the server's: the reader's look, a book's speed, and each
/// show's audio and subtitles, under "tracks.<show>". They seed the preferences until the server has answered once.
private nonisolated enum Legacy {
    static let keys = ["readerTheme", "readerTypeface", "readerZoom", "readerScrolls", "bookSpeed"]

    static func values() -> Preferences.Values {
        let kept = UserDefaults.standard
        var values = Preferences.Values()
        if let theme = kept.string(forKey: "readerTheme"), ["automatic", "white", "sepia", "night"].contains(theme) { values.readerTheme = theme }
        if let typeface = kept.string(forKey: "readerTypeface"), Preferences.typefaces.contains(typeface) { values.readerTypeface = typeface }
        if let zoom = kept.object(forKey: "readerZoom") as? Double { values.readerZoom = min(max((zoom * 10).rounded() / 10, 0.6), 2.4) }
        values.readerScrolls = kept.bool(forKey: "readerScrolls")
        if let speed = (kept.object(forKey: "bookSpeed") as? NSNumber)?.doubleValue,
           let near = Preferences.speeds.first(where: { abs($0 - speed) < 0.01 }) { values.bookSpeed = near }
        for (key, picks) in kept.dictionaryRepresentation() where key.hasPrefix("tracks.") {
            guard let picks = picks as? [String: String] else { continue }
            // "" is what the app kept for Off before Dec 7, and the automatic choice for some: taken as no choice.
            let audio = picks["audio"].flatMap { $0.isEmpty ? nil : $0 }, subtitles = picks["subtitles"].flatMap { $0.isEmpty ? nil : $0 }
            if audio != nil || subtitles != nil { values.tracks[String(key.dropFirst(7))] = .init(audio: audio, subtitles: subtitles) }
        }
        return values
    }
}
