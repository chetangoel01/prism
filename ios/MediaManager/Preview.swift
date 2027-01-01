import Foundation

/// What tests/phone-screens.py asks the app to show, so each screen can be photographed without a tap, as the Mac's
/// Preview. MEDIA_MANAGER_STATE holds words such as "tab:downloads", "tab:movies" or "tab:shows" (Library, on that one;
/// the iPad's own tab), "tab:discover" or "tab:search" (the iPad's), "open:2" (the second poster there),
/// "pair:http://127.0.0.1:4178" (the stand-in's front door to pair with, with a code), "connect:http://127.0.0.1:4178"
/// (Connect, for that server), "join:1" (Connect's button, pressed once), "tailscale:off" (Connect, as if Tailscale
/// were off), "find:address" or "find:scan" (Enter Address, or Scan Code, over Find), "find:none" or "find:blocked" (Find
/// with no server near it, or with Local Network off), "scan:1" (Find as on a phone whose camera reads codes), "welcome:1" (Welcome, once connected), "settings:root" (Settings, from Home's gear or the
/// iPad's popover), "settings:<page>" (one of its pages, as SettingsPage names them: server, services, devices,
/// playback, remembered, downloads, books, typeface, bookPlaces, discover, notifications), "popover:1" (the iPad's server popover, with ten minutes of speeds), "play:movie", "play:episode",
/// "play:book" or "play:mini" (the book, behind the mini player), "play:movie:<TMDB number>" or "play:episode:<Jellyfin
/// ID>" (that one), "at:60" (seconds in), "subtitles:eng" (as if remembered for the show), "paused:1", "search:dune"
/// (on Requests, with "open:N" for a result's sheet; on the iPad, the search tab, with "open:N" for Discover's Nth
/// result's page and "person:N" for the Nth person's), "choose:N" (the Nth trending title's sheet, on the iPad its
/// page), "select:N" (an active request), "explore:top" (Explore, on that order), "filters:set" (on the iPad's Explore,
/// a genre, a decade, a rating and a language), "chart:imdb" (a top list, "after:N" seconds after the rows came on the
/// iPhone; "row:N" brings its Nth movie into view, and
/// "send:plus" or "send:sheet" then asks for it with its + or from its sheet), "send:stay" (with "choose:N", asks for that
/// title and stays), "failed:Twelfth" (on Books, the question about the failed book whose title starts so), "section:device" (scrolls Downloads to this
/// phone's, or On This iPad; "section:downloaded" scrolls Home to On This iPhone), "clear:30" (on Settings' server page,
/// After 30 Days picked: the question), "remove:now" (on Settings' Downloads page, the first download watched and Right
/// Away picked: the question), "download:2" (downloads the first two movies, each as best suits this phone; the stand-in sends
/// the second slowly), "download:<TMDB number>@1080,<TMDB number>@0" (those movies at those heights),
/// "download:episode" (the first episode of the first show with any), "download:book:<Audiobookshelf ID>" (a book's
/// audiobook and ebook), "play:kept" (the first download, from its file), and on a book's page "read:1" (opens the
/// reader), "appearance:1" (its Appearance panel) and "listen:1" (Listen Along). On Books, "books:discover" or
/// "books:library" (that side of its picker), "search:dune" (the library searched for it), and on Discover "search:dune"
/// (Shelfmark's search for it),
/// "book:<Hardcover number>" (that book's page to get: a sheet on the phone, pushed on the iPad; "after:N" N seconds
/// after the rows came) with "get:ebook" or
/// "get:audiobook" (Get pressed; "ask:1" holds it a minute, so nothing is sent) or "copies:1" (Choose a Copy pressed;
/// "pick:1" then picks the most seeded copy and presses Download),
/// "list:hugo" (a top list), "genre:Fantasy" (a genre's books, "_" for a space) and "scroll:next" (Discover from Next
/// in Your Series down; "scroll:lists" and "scroll:browse" from Top Lists and Browse; "scroll:koreader" Settings → Books
/// from KOReader Sync down; "scroll:quality" Settings' server page from Download Quality down; "settings:movieQuality" or "settings:showQuality"
/// opens that kind's quality page). "notice:movie:<TMDB number>", "notice:show:<TVDB number>", "notice:book:<Audiobookshelf ID>",
/// "notice:download" (the first in trouble) or "notice:server" follows a notification about that as a tap on it does, four
/// seconds in, or "after:N" seconds. "limit:5" types that in Download Limit on Settings' server page. "narrow:6" shows the
/// iPad's window as narrow as a phone after 6 seconds, and "wide:6" as it was 6 seconds after that. "sidebar:1" opens its
/// tabs down the side.
nonisolated enum Preview {
    #if STORE
    /// A build for the App Store (ios/build.sh store) reads none, so it has nothing that isn't the app's own.
    private static let words: [Substring] = []
    #else
    private static let words = (ProcessInfo.processInfo.environment["MEDIA_MANAGER_STATE"] ?? "").split(separator: " ")
    #endif

    static func word(_ name: String) -> String? {
        words.first { $0.hasPrefix(name + ":") }.map { String($0.dropFirst(name.count + 1)) }
    }

    static func number(_ name: String) -> Int? { word(name).flatMap(Int.init) }

    /// A picture run: nothing it does is the person's, so no place goes to the KOReader sync server.
    static var isOn: Bool { !words.isEmpty }

    /// Goes where a notification leads, as "notice:" asks, by what the notification itself would hold.
    @MainActor static func notice(_ store: Store) async {
        guard let words = word("notice")?.split(separator: ":", maxSplits: 1).map(String.init), let kind = words.first else { return }
        // In a task of its own, as the one it is called from can end before then.
        _ = await Task { try? await Task.sleep(for: .seconds(number("after") ?? 4)) }.value
        let id = words.last ?? ""
        let link: NoticeLink? = switch kind {
        case "movie": NoticeLink(.movie(Int(id) ?? 0), title: "")
        case "show": store.library?.shows?.first { String($0.tvdbId) == id }?.picture.map(NoticeLink.show)
        case "book": .audiobook(id)
        case "download": (store.downloads?.downloads.first { $0.group == .problem }?.hash).map(NoticeLink.download)
        default: .server
        }
        if let link, let kept = NoticeLink(link.info) { store.follow(kept) }
    }

    @MainActor private static var hasPlayed = false

    /// Downloads as "download:" asks, then plays the first movie, the first show in Continue Watching, the first
    /// download or the first audiobook, as "play:" asks.
    @MainActor static func play(_ store: Store) async {
        // Once: the screen's task runs again when the player closes.
        guard !hasPlayed else { return }
        hasPlayed = true
        if let words = word("download") {
            await store.loadLibrary()
            let movies = store.library?.movies ?? []
            let wanted = Int(words).map { count in movies.prefix(count).map { ($0, DownloadChoice.best(of: $0.choices)?.height ?? 0) } }
                ?? words.split(separator: ",").compactMap { word in
                    let parts = word.split(separator: "@").compactMap { Int($0) }
                    return movies.first { $0.tmdbId == parts.first }.map { ($0, parts.last ?? 0) }
                }
            for (movie, height) in wanted {
                Downloaded.shared.download(.movie(movie.tmdbId, picture: movie.picture), title: movie.title,
                                           subtitle: movie.year > 0 ? String(movie.year) : "", height: height)
            }
            if words == "episode", let show = store.library?.shows?.first(where: { $0.owned > 0 }) {
                await store.loadEpisodes(show)
                if let episode = store.episodes[show.tvdbId]?.episodes.first(where: { !$0.choices.isEmpty }) {
                    Downloaded.shared.download(.episode(episode.id, picture: show.picture), title: episode.title,
                                               subtitle: "\(show.title) · S\(episode.season) E\(episode.number)", height: 0)
                }
            }
            // "book:<Audiobookshelf ID>" downloads a book's audiobook, and its ebook, as its Download does.
            if words.hasPrefix("book:") {
                await store.loadBooks()
                if let book = store.books?.books.first(where: { $0.audiobook?.item == String(words.dropFirst(5)) }), let audio = book.audiobook {
                    Downloaded.shared.download(.book(audio.item, picture: book.picture), title: book.title,
                                               subtitle: book.authors.joined(separator: ", "), height: 0)
                    if let ebook = book.ebook { await Reader.shared.keep(ebook.item, audio: audio.item, title: book.title) }
                }
            }
        }
        // "forget:kept" removes the first download, as Remove Download does.
        if word("forget") != nil, let title = Downloaded.shared.titles.first { Downloaded.shared.remove(title) }
        guard let what = word("play") else { return }
        let player = Player.shared
        var playable: Playable?
        if what == "kept" {
            playable = Downloaded.shared.titles.first?.playable
        } else if what.hasPrefix("movie:"), let tmdb = Int(what.dropFirst(6)) {
            playable = .movie(tmdb)
        } else if what.hasPrefix("episode:") {
            playable = .episode(String(what.dropFirst(8)))
        } else if what == "movie" || what == "episode" {
            await store.loadLibrary()
            playable = what == "movie" ? store.library?.movies?.first.map { .movie($0.tmdbId, picture: $0.picture) }
                : store.upNext.first.map { .episode($0.episode.id, picture: $0.show.picture) }
        } else {
            await store.loadBooks()
            playable = store.books?.books.first { $0.audiobook != nil }.map { .book($0.audiobook!.item, picture: $0.picture) }
        }
        guard let playable else { return }
        try? await Task.sleep(for: .seconds(1))     // The window is up, for the player to show over.
        // A task of its own, as a tap starts: showing the player ends the screen's task, and would cancel the call.
        Task {
            await player.play(playable, fromStart: false)
            if what == "mini" { player.isShowingBook = false }
            if word("paused") != nil {
                try? await Task.sleep(for: .seconds(3))
                player.togglePlay()
            }
        }
    }
}
