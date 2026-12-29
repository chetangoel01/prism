import Foundation

// The helper's replies the phone reads, as the Mac app has them in its view files (LibraryView.swift, BooksView.swift,
// Player.swift, Delete.swift). Copied for the alpha; they move to a file both apps compile once the Mac's player work
// has landed. Keep them in step with those until then.

/// The helper's `library` reply: what Radarr and Sonarr have files for. `errors` names each app that did not answer, or
/// Jellyfin; its part is then as the helper last read it. A list is nil only when it never was.
nonisolated struct Library: Codable {
    struct Movie: Codable, Identifiable, Hashable {
        struct Video: Codable, Hashable { let resolution, range, codec: String }
        struct Audio: Codable, Hashable {
            let codec, channels: String
            let languages: [String]
        }
        let id, tmdbId, year, size, runtime: Int
        let title, quality, label, certification, overview: String
        let picture: String?
        /// From edge to edge at the top of its page. Empty from a helper older than Dec 5.
        let backdrop: String?
        let added: Double?
        /// Empty when Radarr has not read the file's details.
        let video: Video?
        let audio: Audio?
        let subtitles, genres: [String]
        /// Nil when Jellyfin hasn't added it, or didn't answer.
        let viewing: Viewing?
        /// What a download of it can be; empty when Jellyfin hasn't added it.
        let choices: [DownloadChoice]
        /// False while Jellyfin, which plays it, is still adding its file, in the first minutes after it downloaded. Nil
        /// from a helper older than Dec 23.
        var ready: Bool?
        /// Taken off Continue Watching and not played since. Nil from a helper older than Dec 23.
        var left: Bool?
        /// Why it came as a lesser copy (LesserNote), while its file is the one the server's media selector took as nothing
        /// better was shared. Nil for any other, and from a helper older than release 10.
        var note: String?
    }
    struct Show: Codable, Identifiable, Hashable {
        /// Episodes that have aired or are in the library. Season 0, the specials, only lists what is there.
        struct Season: Codable, Hashable, Identifiable {
            let number, owned, total, size: Int
            /// Why some or all of its episodes came as lesser copies, as Movie's `note`.
            var note: String?
            var id: Int { number }
        }
        let id, tvdbId, year, size, owned, total: Int
        let title, status, overview: String
        let picture, backdrop: String?
        /// The show's name as a picture, for over its backdrop. Radarr has none for movies.
        let logo: String?
        let added: Double?
        let genres: [String]
        let seasons: [Season]
        /// For its ratings. Nil from a helper older than Dec 7, or when Sonarr doesn't know it.
        var tmdbId: Int?
    }
    /// A video of the person's own that Jellyfin plays and Radarr doesn't know, by Jellyfin's ID. `picture` is one
    /// Jellyfin made from the video ("video:" and its ID), if it made one.
    struct Video: Codable, Identifiable, Hashable {
        let id, title: String
        let year, runtime: Int
        let added: Double?
        let viewing: Viewing?
        let picture: String?
        var playable: Playable { .video(id, picture: picture) }
    }
    let movies: [Movie]?
    let shows: [Show]?
    /// Nil from a helper older than release 12, and when Jellyfin was never read.
    var videos: [Video]?
    let errors: [String]
}

nonisolated enum BookFormat: String, CaseIterable, Hashable {
    case ebook, audiobook
    var name: String { self == .ebook ? "Ebook" : "Audiobook" }
    var symbol: String { self == .ebook ? "book.closed" : "headphones" }
}

/// The helper's `bookLibrary` reply: one entry per book, whichever formats and folders it has in Audiobookshelf.
nonisolated struct BookLibrary: Codable {
    struct Book: Codable, Identifiable, Hashable {
        /// `item` is the format's own item in Audiobookshelf, which can differ from the book's.
        struct Ebook: Codable, Hashable {
            let item: String
            let size: Int
        }
        struct Audiobook: Codable, Hashable {
            let item: String
            let size: Int
            let duration: Double
            let narrators: [String]
            /// Where the person is in it, whether they finished it, and when they last listened (0 if they
            /// took it off Continue Listening).
            let place: Double?
            let finished: Bool?
            let heard: Double?

            /// Where Play picks up: nowhere for a book not started or finished.
            var resumeAt: Double? { (place ?? 0) > 0 && finished != true ? place : nil }
            /// "42%", or "Finished"; nothing for a book not started.
            var progress: String? {
                if finished == true { return "Finished" }
                guard let resumeAt, duration > 0 else { return nil }
                return min(resumeAt / duration, 0.99).formatted(.percent.precision(.fractionLength(0)))
            }
            /// "12 hr 5 min left".
            var left: String { timeLeft(duration - (resumeAt ?? 0)) }
        }
        let id, title, subtitle: String
        let authors: [String]
        let year, series, volume: String
        let ebook: Ebook?
        let audiobook: Audiobook?
        let added: Double
        let picture: String?

        var author: String { authors.joined(separator: ", ") }
        var formats: Set<BookFormat> { Set([ebook == nil ? nil : .ebook, audiobook == nil ? nil : .audiobook].compactMap(\.self)) }
        /// Whether typed words narrow the library to it: by its title, its author or its series.
        func matches(_ words: String) -> Bool {
            words.isEmpty || [title, author, series].contains { $0.localizedStandardContains(words) }
        }
        /// "Sherlock Holmes 2 · 1890", the series and volume, then the year.
        var about: String {
            [[series, volume].filter { !$0.isEmpty }.joined(separator: " "), year].filter { !$0.isEmpty }.joined(separator: " · ")
        }
    }
    let books: [Book]
}

/// Whether a Shelfmark book or download is one in the library, as the Mac's.
nonisolated enum BookMatch {
    static func words(_ text: String) -> String {
        text.folding(options: .diacriticInsensitive, locale: nil).lowercased().replacing("&", with: " and ")
            .split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }

    /// "Doyle, Arthur Conan" as "Arthur Conan Doyle". A suffix after the comma, as in "King, Jr.", stays.
    static func person(_ name: String) -> String {
        let name = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard let comma = name.range(of: ", ") else { return name }
        let last = name[..<comma.lowerBound], first = name[comma.upperBound...]
        if first.isEmpty || first.contains(",") || first.wholeMatch(of: /(?i)(jr|sr|i+|iv|phd|md)\.?/) != nil { return name }
        return "\(first) \(last)"
    }

    /// "Cixin Liu & Liu, Cixin" is one person.
    static func people(_ names: [String]) -> Set<String> {
        Set(names.flatMap { $0.split(separator: /\s*(?:&|;)\s*/) }.map { words(person(String($0))) }.filter { !$0.isEmpty })
    }

    /// Same author, same title; a subtitle after a colon counts only when both have one.
    static func same(title: String, authors: [String], as book: BookLibrary.Book) -> Bool {
        let parts = title.split(separator: ":", maxSplits: 1)
        let main = String(parts.first ?? ""), subtitle = parts.count > 1 ? String(parts[1]) : ""
        return !people(authors).isDisjoint(with: people(book.authors)) && words(main) == words(book.title)
            && (words(subtitle).isEmpty || words(book.subtitle).isEmpty || words(subtitle) == words(book.subtitle))
    }
}

/// The helper's `bookAbout` reply: what a book's page shows beyond the library's list, from Audiobookshelf, and
/// whether it can be read along with now. As the Mac's.
nonisolated struct BookAbout: Decodable {
    struct Chapter: Decodable, Hashable {
        let title: String
        let start, end: Double
    }
    let description: String
    let genres: [String]
    /// `published` is "2012-04-18", or a year alone.
    let publisher, published, language, isbn, asin: String
    /// The audiobook's.
    let chapters: [Chapter]
    let audioFiles: Int
    /// "epub", "pdf".
    let ebookFormat: String
    /// `unavailable` for a book without an ebook and an audiobook in one file.
    let readAlong: ReadAlong.State
    /// Hardcover's score and the Goodreads and StoryGraph links; nil from a helper older than them.
    let ratings: BookRatings?

    /// "Apr 18, 2012", or "2012".
    var publishedName: String {
        let parts = published.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, let date = DateComponents(calendar: .current, year: parts[0], month: parts[1], day: parts[2]).date else {
            return parts.first.map(String.init) ?? ""
        }
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    /// "English" for Audiobookshelf's "en", "en-US" or "English"; nothing for "und".
    var languageName: String {
        let code = language.trimmingCharacters(in: .whitespaces)
        guard !code.isEmpty, code.lowercased() != "und" else { return "" }
        guard code.count <= 3 || code.contains("-") || code.contains("_") else { return code }
        return Locale.current.localizedString(forLanguageCode: code) ?? code
    }

    /// "Ready", "Matching the audiobook to the text" and so on, for a book's Information.
    var readAlongName: String {
        switch readAlong {
        case .ready: "Ready"
        case .aligning: "Matching the audiobook to the text"
        case .failed: "The audiobook couldn’t be matched to the text"
        case .idle: "Open the book and choose Listen Along to match it"
        case .unavailable: "Needs an English audiobook in one file"
        }
    }
}

/// The helper's `play` reply: what to stream and where the person left off. A movie's address carries this Mac's own
/// Jellyfin sign-in, so neither it nor an error about it ever reaches the screen.
nonisolated struct Playback: Codable {
    struct Chapter: Codable, Hashable {
        let title: String
        let start: Double
    }
    struct Subtitles: Codable, Hashable {
        let title: String
        let index: Int
        /// Picture-based: Jellyfin burns them into the picture, in a stream of their own.
        let burnIn: Bool
        /// As Jellyfin has it ("eng"), or "".
        let language: String
        /// Only the lines spoken in another language. Nil from a helper older than Dec 7.
        let forced: Bool?
    }
    struct Audio: Codable, Hashable {
        let title: String
        let index: Int
        let language: String
    }
    let what, id, session, source, title, subtitle: String
    let url: URL
    /// Jellyfin's list of streams, which names every text subtitle for the system's player to draw. A phone's
    /// movies and episodes have one; a book and the stand-in's test media don't.
    let master: URL?
    let mime: String?
    /// Bits a second: what streams, and what the file has. Nil for a book.
    let bitrate, sourceBitrate: Int?
    /// The cap it streams under (0 for none): Automatic asks with -1 and the server picks where it starts, by where this
    /// device is. What streams, in words ("4K HDR · 11 Mbps"), and whether the device is on the server's network
    /// ("home") or "away". Nil from a helper older than Dec 11, and for a book or a download.
    var cap: Int? = nil
    var stream: String? = nil
    var network: String? = nil
    let position, duration: Double
    /// The episode after this one in its show.
    struct Next: Codable, Hashable {
        let id, title, subtitle: String
    }
    /// An intro, a recap or the credits, as Intro Skipper found them on the server.
    struct Segment: Codable, Hashable {
        let kind: String
        let start, end: Double
    }
    let chapters: [Chapter]
    let subtitles: [Subtitles]
    let picture: String?
    let next: Next?
    let segments: [Segment]
    /// The file's audio, and the one streaming. A book has none to choose.
    let audio: [Audio]
    let audioIndex: Int?
    /// An episode's show, whose audio and subtitles are remembered.
    let show: String?
    /// The title's original language ("hin"), or "", which audio with no language is taken to be in. Nil from a helper
    /// older than Dec 7.
    let original: String?
    /// Jellyfin's trickplay pictures, for the timeline: sheets of `columns` by `rows`, one picture every `interval`
    /// seconds. None until Jellyfin has made them, for a book, and for a download, which has its own file to look in.
    struct Thumbnails: Codable, Hashable {
        let width, height, columns, rows, count: Int
        let interval: Double
    }
    let thumbnails: Thumbnails?

    var isBook: Bool { what == "book" }
    /// Downloaded to this Mac: no session on the server, and nothing to switch. (The stand-in for the server streams
    /// files too, so the address doesn't tell.)
    var isKept: Bool { session.isEmpty }
    var credits: Segment? { segments.first { $0.kind == "credits" } }
}

/// Something the details panels play.
nonisolated struct Playable: Hashable {
    /// A video is one of the person's own that Radarr doesn't know (the library's `videos`), by Jellyfin's ID.
    enum Kind: String { case movie, episode, video, book }
    let kind: Kind
    /// A TMDB number for a movie, else Jellyfin's or Audiobookshelf's ID.
    let id: String
    /// Its poster, for Now Playing.
    var picture: String?

    static func movie(_ tmdb: Int, picture: String? = nil) -> Playable { Playable(kind: .movie, id: String(tmdb), picture: picture) }
    static func episode(_ id: String, picture: String? = nil) -> Playable { Playable(kind: .episode, id: id, picture: picture) }
    static func book(_ id: String, picture: String? = nil) -> Playable { Playable(kind: .book, id: id, picture: picture) }
    static func video(_ id: String, picture: String? = nil) -> Playable { Playable(kind: .video, id: id, picture: picture) }
    /// Whichever episode of the show with this picture plays, for its Play's spinner before the episode is known.
    static func show(picture: String?) -> Playable { Playable(kind: .episode, id: "", picture: picture) }
}

/// Where the person is in a movie or an episode, as Jellyfin keeps it.
nonisolated struct Viewing: Codable, Hashable {
    let position: Double
    let played: Bool
    /// When it was last played. Nil when it never was, and from a helper older than Dec 23.
    var last: Double?
}

/// The helper's `episodes` reply: what Jellyfin has of one show, in order, and the one to play next.
nonisolated struct Episodes: Codable {
    struct Episode: Codable, Identifiable, Hashable {
        let id, title: String
        /// Its length in seconds.
        let season, number, runtime: Int
        let position: Double
        let played: Bool
        let choices: [DownloadChoice]
        /// The episode's own picture, at 16:9. Nil from a helper older than Dec 7, or when TMDB and TVDB have none.
        let still: String?
        /// What happens in it. Nil from a helper older than Dec 7's second change.
        let overview: String?
    }
    let episodes: [Episode]
    let next: String?
    /// Jellyfin's ID for the show, under which its audio language is remembered.
    let show: String?
    /// When one of them was last played, and whether the show was taken off Continue Watching and not played since. Nil
    /// from a helper older than Dec 23.
    var last: Double?
    var left: Bool?
}

/// Something that can be deleted for good: its files, its downloads and its request.
nonisolated enum Deletable: Hashable {
    case movie(tmdb: Int), show(tvdb: Int), download(hash: String), book(id: String)

    var fields: [String: Any] {
        switch self {
        case .movie(let id): ["what": "movie", "id": id]
        case .show(let id): ["what": "show", "id": id]
        case .download(let hash): ["what": "download", "id": hash]
        case .book(let id): ["what": "book", "id": id]
        }
    }
}

/// What the server would delete, worked out there. Deleting goes ahead only if this is still what it finds.
nonisolated struct DeletePlan: Decodable, Identifiable {
    struct Item: Decodable {
        let kind: String
        let size: Int
    }

    let title, digest: String
    let items: [Item]
    let kindle: Bool
    var id: String { digest }

    var message: String {
        let names = ["library": "library copy", "download": "download", "request": "request", "ebook": "ebook", "audiobook": "audiobook"]
        let parts = items.map { (names[$0.kind] ?? $0.kind) + ($0.size > 0 ? " (\(fileSize($0.size)))" : "") }
        return "Deleted for good: " + parts.formatted(.list(type: .and)) + "."
            + (kindle ? " The copy on the Kindle book server stays." : "")
    }
}


/// The helper's `services` reply. Ids and health stay strings, so a new value never fails to decode.
nonisolated struct ServiceStatus: Codable {
    struct Service: Codable, Identifiable, Hashable {
        let id: String
        /// Empty when its source did not answer.
        let running: Bool?
        /// healthy, unhealthy or starting. Empty for a part without a health check.
        let health: String?
        let started: Double?
        let restarting: Bool
        let problem: String?
        let canRestart: Bool
    }
    struct Indexer: Codable, Identifiable, Hashable {
        let name: String
        let enabled: Bool
        /// Set while Prowlarr has it off after failures.
        let disabledUntil: Double?
        /// Prowlarr reaches it through the server's VPN. Nil from a server before release 15.
        let vpn: Bool?
        var id: String { name }
        var isFailing: Bool { enabled && disabledUntil != nil }
    }
    /// Something setup left to do, or that went missing since: the part, its state in a few words, a sentence, and the
    /// button that puts it right (`fix`: prowlarr, sync, vpn or repair). Only sync works away from the server's Mac.
    struct Missing: Codable, Identifiable, Hashable {
        let id, fix, name, state, words: String
        var symbol: String {
            switch fix {
            case "prowlarr", "sync": "magnifyingglass"
            case "vpn": id == "forwarding" ? "arrow.left.arrow.right" : "lock.shield"
            default: id == "site-vpn" ? "lock.shield" : id.hasPrefix("link") ? "link" : "arrow.down.circle"
            }
        }
    }
    let docker, stackOff: Bool
    let services: [Service]
    /// Empty when Prowlarr did not answer.
    let indexers: [Indexer]?
    /// Nil from a helper older than release 12.
    var missing: [Missing]?
}

/// What each part does, its product, its symbol and what stops while it restarts. An id it does not know still shows.
nonisolated struct Part {
    let name, product, symbol: String
    var whileRestarting = ""

    static func named(_ id: String) -> Part {
        switch id {
        case "gluetun": Part(name: "VPN", product: "Gluetun", symbol: "lock.shield")
        case "qbittorrent": Part(name: "Downloads", product: "qBittorrent", symbol: "arrow.down.circle")
        case "radarr": Part(name: "Movies", product: "Radarr", symbol: "film",
                            whileRestarting: "Movie searches and imports stop while Radarr restarts.")
        case "sonarr": Part(name: "TV Shows", product: "Sonarr", symbol: "tv",
                            whileRestarting: "Show searches and imports stop while Sonarr restarts.")
        case "prowlarr": Part(name: "Indexers", product: "Prowlarr", symbol: "magnifyingglass",
                              whileRestarting: "Searches for movies, shows and ebooks stop while Prowlarr restarts.")
        case "byparr": Part(name: "Cloudflare Bypass", product: "Byparr", symbol: "shield.lefthalf.filled",
                            whileRestarting: "Searches on indexers behind Cloudflare fail while Byparr restarts.")
        case "seerr": Part(name: "Requests", product: "Seerr", symbol: "plus.magnifyingglass",
                           whileRestarting: "Requests stop working while Seerr restarts.")
        case "port-sync": Part(name: "Port Forwarding", product: "port-sync", symbol: "arrow.left.arrow.right")
        case "shelfmark": Part(name: "Books", product: "Shelfmark", symbol: "books.vertical",
                               whileRestarting: "Book searches and downloads stop while Shelfmark restarts.")
        case "audiobookshelf": Part(name: "Book Library", product: "Audiobookshelf", symbol: "headphones",
                                    whileRestarting: "Anyone listening or reading is cut off while Audiobookshelf restarts.")
        case "jellyfin": Part(name: "Streaming", product: "Jellyfin", symbol: "play.tv")
        case "selector": Part(name: "Source Selection", product: "Media selector", symbol: "sparkle.magnifyingglass")
        case "vpn-proxy": Part(name: "VPN for Search Sites", product: "Prism", symbol: "lock.shield")
        default: Part(name: id, product: "", symbol: "shippingbox")
        }
    }
}

