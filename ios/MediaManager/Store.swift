import SwiftUI

/// What the screens show, read from the server and shared between them, so Home and the library tabs agree.
@Observable final class Store {
    static let shared = Store()

    /// A show with an episode the person is part way through, or the next one after the last they watched.
    struct UpNext: Identifiable, Hashable {
        let show: Library.Show
        let episode: Episodes.Episode
        /// When any of its episodes was last played, or 0 from a helper older than Dec 23.
        let last: Double
        var id: String { episode.id }
    }

    var alert: String?
    private(set) var library: Library?
    private(set) var libraryFailure: String?
    @ObservationIgnored private var awaiting: Task<Void, Never>?
    private(set) var books: BookLibrary?
    private(set) var booksFailure: String?
    private(set) var downloads: DownloadList?
    /// Why the list's last read failed: ServerState tells a refusal from no answer. Not a read while the server is out of
    /// reach (Reach): the tabs stay as they were under the offline screen.
    private(set) var downloadsError: (any Error)?
    var downloadsFailure: String? { downloadsError?.localizedDescription }
    /// Each download's picture by hash: the poster of the title Radarr or Sonarr downloaded it for, or a book's cover.
    private(set) var pictures: [String: String] = [:]
    @ObservationIgnored private var askedForPictures: (hashes: Set<String>, time: Date)?
    private(set) var services: ServiceStatus?
    private(set) var upNext: [UpNext] = []
    /// Each show's episodes, as last read.
    private(set) var episodes: [Int: Episodes] = [:]
    /// Each movie's logo by TMDB number, once the server has answered (nil inside: it has none).
    private(set) var movieLogos: [Int: String?] = [:]
    /// For the iPad's server button: the VPN, the speed limits, and the last ten minutes of download speeds.
    private(set) var vpn: VPN?
    /// The VPN's last read failed, as with Docker stopped: what it said before may not hold.
    private(set) var vpnIsUnknown = false
    private(set) var settings: Settings?
    private(set) var history: [(time: Date, speed: Int)] = []
    private(set) var isChangingLimit = false
    /// Devices asking to connect, and those this one has already shown: answered, or left for another device to.
    private(set) var joining: [JoinRequest] = []
    private var shownRequests: Set<String> = []
    /// The screens that can show the Allow sheet, the top-most last (AllowsRequests).
    var askers: [UUID] = []

    /// The next request to show. Five minutes old is too old: a reply kept from before can carry one long gone.
    var joinRequest: JoinRequest? { joining.first { $0.isCurrent && !shownRequests.contains($0.id) } }

    /// For a page Docker stopped with the rest: "Docker isn’t running. Downloads, requests and books are stopped. Movies
    /// and shows still play."
    var withoutDocker: String? {
        server == .dockerDown ? services.map { "Docker isn’t running. " + $0.withoutDocker } : nil
    }

    /// What needs the person, as the Mac's Home and server button list it. Nothing while the server doesn't answer.
    var problems: [Problem] {
        server == .notAnswering ? [] : Problem.all(downloads: downloadsError == nil ? downloads : nil, services: services)
    }
    var server: ServerState { ServerState(downloads: downloadsError, services: services) }
    /// Home waits for the first downloads list, which comes with its screen's reply, so what needs attention is there
    /// on its first frame rather than pushing the rest down when it comes. A second and a half at most: a server at home
    /// answers in about 0.3 s, and when it doesn't, last session's Home shows rather than a spinner.
    private(set) var isAwaitingDownloads = true

    /// Where a tapped notification leads, until a tab takes it. A title opens on the tab on show, over the page there, so
    /// Back returns to it (OpensTitles); a download on Downloads; the server's parts in Settings.
    private(set) var following: NoticeLink?

    @ObservationIgnored private var leading: Task<Void, Never>?

    /// Closes what covers the tabs first: a sheet, the reader or the player. Out of reach the tabs are under the offline
    /// screen, so it waits for the server, a minute at most: an app the tap woke may only not know yet that it is back.
    /// What no tab took in a minute is let go.
    func follow(_ link: NoticeLink) {
        leading?.cancel()
        leading = Task {
            for _ in 0..<240 where !Reach.shared.isOnline { try? await Task.sleep(for: .milliseconds(250)) }
            guard Reach.shared.isOnline, !Task.isCancelled else { return }
            let windows = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }
            for window in windows { window.rootViewController?.dismiss(animated: false) }
            following = link
            try? await Task.sleep(for: .seconds(60))
            if !Task.isCancelled, following == link { following = nil }
        }
    }

    func followed() { following = nil }

    /// What was last read, kept on this phone, so the screens show it at once and offline.
    init() {
        library = Remembered.value("library")
        books = Remembered.value("bookLibrary")
        for show in library?.shows ?? [] { episodes[show.tvdbId] = Remembered.value("episodes", ["tvdb": show.tvdbId]) }
        findUpNext()
        Task {
            try? await Task.sleep(for: .milliseconds(1500))
            isAwaitingDownloads = false
        }
    }

    func loadLibrary() async {
        do {
            let read: Library = try await Helper.call("library", timeout: 40)
            keep(read)
            await loadUpNext()
        } catch where !(error is CancellationError) {
            libraryFailure = error.localizedDescription
        } catch {}
        awaitReady()
    }

    /// An app that did not answer keeps its last list, as on the Mac.
    private func keep(_ read: Library) {
        library = Library(movies: read.movies ?? library?.movies, shows: read.shows ?? library?.shows,
                          videos: read.videos ?? library?.videos, errors: read.errors)
        libraryFailure = nil
    }

    /// While a movie is getting ready, the library is read again every quarter of a minute, so its Play comes by itself.
    private func awaitReady() {
        awaiting?.cancel()
        guard library?.movies?.contains(where: { $0.ready == false }) == true else { return }
        awaiting = Task {
            repeat { try? await Task.sleep(for: .seconds(15)) } while !Task.isCancelled && !Reach.shared.isOnline
            guard !Task.isCancelled else { return }
            if let read: Library = try? await Helper.call("library", timeout: 40) { keep(read) }
            awaitReady()
        }
    }

    /// This device connected to another server, or is about to: what it read from the last one goes, so no screen shows
    /// it in the meantime. (The Apple TV, which can be paired with one server after another.)
    func forgetServer() {
        (library, libraryFailure, books, booksFailure, downloads, downloadsError) = (nil, nil, nil, nil, nil, nil)
        (pictures, upNext, episodes, movieLogos, joining) = ([:], [], [:], [:], [])
        (services, vpn, settings, history) = (nil, nil, nil, [])
    }

    func loadBooks() async {
        guard ServerParts.shared.has("books") else { return }
        do { (books, booksFailure) = (try await Helper.call("bookLibrary", timeout: 40), nil) } catch where !(error is CancellationError) {
            booksFailure = error.localizedDescription
        } catch {}
    }

    func loadDownloads() async {
        do {
            let read: DownloadList = try await Helper.call("downloads")
            if downloadsError != nil { Task { await loadServices() } }     // Answering again: or Docker stopped would still show.
            (downloads, downloadsError) = (read, nil)
            joining = read.joining
            Notifier.shared.notice(read)
            history.append((.now, read.downloadSpeed))
            history.removeAll { $0.time.timeIntervalSinceNow < -600 }
        } catch where !(error is CancellationError) {
            // As the Mac's: unanswered waits for the ping, and refused for the first time reads the stack's parts at once.
            if case Helper.Failure.noAnswer = error, Reach.shared.isOnline { _ = await Reach.shared.isThere() }
            if downloadsError == nil, case Helper.Failure.refused = error { Task { await loadServices() } }
            if Reach.shared.isOnline { downloadsError = error }
        } catch {}
        isAwaitingDownloads = false
        if let downloads { await findPictures(for: Set(downloads.downloads.map(\.hash))) }
    }

    /// Asks when there are new downloads, and now and then for any that had no picture, as the Mac does: the helper
    /// reads all of Radarr's and Sonarr's history for them.
    private func findPictures(for hashes: Set<String>) async {
        guard !hashes.isSubset(of: pictures.keys) else { return }
        if let asked = askedForPictures, asked.hashes == hashes, asked.time.timeIntervalSinceNow > -300 { return }
        askedForPictures = (hashes, .now)
        if let found: DownloadPictures = try? await Helper.call("pictures", timeout: 40) { pictures = found.pictures }
    }

    /// Only the requests to connect, for the tabs that don't read the downloads.
    func loadJoining() async {
        struct Read: Decodable { let joining: [JoinRequest] }
        if let read: Read = try? await Helper.call("joining") {
            joining = read.joining
            Notifier.shared.notice(joining: read.joining)
        }
    }

    func showing(_ request: JoinRequest) { shownRequests.insert(request.id) }

    func answer(_ request: JoinRequest, allow: Bool) async {
        do { let _: Nothing = try await Helper.call(allow ? "allow" : "deny", ["id": request.id]) } catch { alert = error.localizedDescription }
        await loadDownloads()
    }

    /// The library's movie or show a download's picture belongs to, to open from Downloads.
    func movie(picture: String?) -> Library.Movie? { picture == nil ? nil : library?.movies?.first { $0.picture == picture } }
    func show(picture: String?) -> Library.Show? { picture == nil ? nil : library?.shows?.first { $0.picture == picture } }

    func loadServices() async {
        if let read: ServiceStatus = try? await Helper.call("services", timeout: 40) { services = read }
    }

    /// As the Mac's: while it changes, again every five seconds, and a read that fails then says nothing.
    func loadVPN() async {
        guard ServerParts.shared.has("vpn") else { return }
        while !Task.isCancelled {
            do {
                let read: VPN = try await Helper.call("vpn", timeout: 40)
                (vpn, vpnIsUnknown) = (read, false)
                Notifier.shared.notice(read)
            } catch where !Task.isCancelled {
                vpnIsUnknown = vpn?.isChanging != true
            } catch {}
            guard vpn?.isChanging == true else { return }
            try? await Task.sleep(for: .seconds(5))
        }
    }

    /// qBittorrent's, which runs only behind the VPN.
    func loadSettings() async {
        guard ServerParts.shared.has("vpn") else { return }
        if let read: Settings = try? await Helper.call("settings") { settings = read }
    }

    /// Changes only the download limit. The upload limit is read first, so it stays as it is.
    func setDownloadLimit(_ bytes: Int) async {
        guard !isChangingLimit else { return }
        isChangingLimit = true
        defer { isChangingLimit = false }
        do {
            let current: Settings = try await Helper.call("settings")
            settings = try await Helper.call("setLimits", ["download": bytes, "upload": current.uploadLimit])
        } catch {
            alert = changeProblem(error)
            await loadSettings()
        }
    }

    /// A logo or episode list that came with a screen, so the page opens with it in place.
    func keepLogo(_ logo: String?, for tmdb: Int) {
        if movieLogos[tmdb] == nil { movieLogos[tmdb] = .some(logo) }
    }

    func keepEpisodes(_ list: Episodes, for tvdb: Int) {
        if episodes[tvdb] == nil { episodes[tvdb] = list }
    }

    func loadLogo(_ tmdb: Int) async {
        struct Reply: Decodable { let logo: String? }
        guard movieLogos[tmdb] == nil, let read: Reply = try? await Helper.call("movieLogo", ["tmdb": tmdb], timeout: 8) else { return }
        movieLogos[tmdb] = .some(read.logo)
    }

    func loadEpisodes(_ show: Library.Show) async {
        if let read: Episodes = try? await Helper.call("episodes", ["tvdb": show.tvdbId], timeout: 40) {
            episodes[show.tvdbId] = read
        }
    }

    /// For Continue Watching: each show's episode up next, where the person has started the show. Jellyfin keeps where
    /// the person is per episode, so each show with episodes is asked, a few at a time.
    private func loadUpNext() async {
        let shows = (library?.shows ?? []).filter { $0.owned > 0 }
        await withTaskGroup(of: Void.self) { group in
            for show in shows.prefix(40) { group.addTask { await self.loadEpisodes(show) } }
        }
        findUpNext()
    }

    private func findUpNext() {
        let shows = (library?.shows ?? []).filter { $0.owned > 0 }
        upNext = shows.compactMap { show in
            guard let list = episodes[show.tvdbId], list.left != true, let next = list.episodes.first(where: { $0.id == list.next }),
                  list.episodes.contains(where: { $0.played || $0.position > 0 }), !next.played else { return nil }
            return UpNext(show: show, episode: next, last: list.last ?? 0)
        }
    }

    /// Whether the show is on Continue Watching.
    func isUpNext(_ show: Library.Show) -> Bool {
        upNext.contains { $0.show.tvdbId == show.tvdbId && !Watched.shared.hides(show, played: $0.last) }
    }

    /// After playing: what changed, read again once the server has the place.
    func reread(after kind: Playable.Kind) async {
        if kind == .book { await loadBooks() } else { await loadLibrary() }
    }

    /// After something was marked as watched or taken off Continue Watching. An episode's show first: its page may be on show.
    func reread(afterMarking episode: String?) async {
        if let episode, let show = library?.shows?.first(where: { episodes[$0.tvdbId]?.episodes.contains { $0.id == episode } == true }) {
            await loadEpisodes(show)
        }
        await loadLibrary()
    }

    func refreshEverything() async {
        Screens.shared.begin(unlessWithin: 60)     // In one reply, unless one was just asked for.
        await ServerParts.shared.read()     // First: whether to read the books at all.
        async let library: Void = loadLibrary()
        async let books: Void = loadBooks()
        async let downloads: Void = loadDownloads()
        async let services: Void = loadServices()
        _ = await (library, books, downloads, services)
    }

    /// Returns whether the server confirmed the change.
    @discardableResult
    func change(_ action: String, _ fields: [String: Any]) async -> Bool {
        do {
            let _: Nothing = try await Helper.call(action, fields)
            await loadDownloads()
            return true
        } catch {
            alert = changeProblem(error)
            await loadDownloads()
            return false
        }
    }
}
