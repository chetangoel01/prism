import SwiftUI

/// What's going on: what needs attention, what the person is part way through, what is
/// downloading and what just arrived.
struct HomeScreen: View {
    let openDownloads: () -> Void
    @Environment(Store.self) private var store
    @State private var isShowingSettings = Preview.word("settings") != nil
    @State private var reading: Reader.Book?

    var body: some View {
        NavigationStack {
            ScrollViewReader { scroller in
                ScrollView {
                    VStack(alignment: .leading, spacing: 30) {
                        OfflineNote()
                        if Reach.shared.isOnline, store.isAwaitingDownloads {
                            // Until the downloads list comes with the screen's reply, so Needs Attention is there first.
                            ProgressView().frame(maxWidth: .infinity).padding(.top, 120)
                        } else {
                            // Offline, only what is on this phone.
                            if Reach.shared.isOnline { attention }
                            continueWatching
                            continueListening
                            onThisDevice.id("downloaded")
                            if Reach.shared.isOnline {
                                downloading
                                recentlyAdded
                            } else if Downloaded.shared.titles.isEmpty, Downloaded.shared.waiting.isEmpty, Downloaded.shared.ebooksAlone.isEmpty {
                                NothingDownloaded()
                            }
                            if Reach.shared.isOnline, store.library == nil, store.libraryFailure != nil, store.downloads == nil {
                                EmptyScreen(title: "\(Helper.serverName) Isn’t Answering", symbol: "wifi.exclamationmark",
                                            message: "Check that Tailscale is on, on this \(UIDevice.current.model), and that \(Helper.serverName) is awake.",
                                            action: ("Try Again", { Task { await store.refreshEverything() } }))
                            } else if Reach.shared.isOnline, store.library == nil, store.downloads == nil {
                                // Until the screen's reply comes, as on the iPad and the Mac.
                                ProgressView().frame(maxWidth: .infinity).padding(.top, 120)
                            }
                        }
                    }
                    .padding(.vertical, 8)
                }
                .task {
                    // "section:downloaded" scrolls to On This iPhone, for tests/phone-screens.py.
                    guard Preview.word("section") == "downloaded" else { return }
                    try? await Task.sleep(for: .seconds(4))
                    withAnimation { scroller.scrollTo("downloaded", anchor: .top) }
                }
            }
            .navigationTitle("Home")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Settings", systemImage: "gearshape") { isShowingSettings = true }
                }
            }
            .sheet(isPresented: $isShowingSettings) { SettingsScreen() }
            .fullScreenCover(item: $reading) { _ in ReaderScreen() }
            .onChange(of: reading) { if let reading { Task { await Reader.shared.open(reading) } } }
            .refreshable { await store.pulled("home") { await store.refreshEverything() } }
            .task { await store.refreshEverything() }
            .task {
                // Downloads move quickly; the rest is read when the screen opens or is pulled down.
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(5))
                    await store.loadDownloads()
                }
            }
            .libraryDestinations()
        }
    }

    // MARK: Needs attention

    private struct Problem: Identifiable {
        let id, title, detail, symbol: String
    }

    private var problems: [Problem] {
        var found: [Problem] = []
        for download in store.downloads?.downloads ?? [] where download.group == .problem {
            found.append(Problem(id: download.hash, title: download.title, detail: download.messages.first ?? download.detail,
                                 symbol: "exclamationmark.triangle.fill"))
        }
        for title in store.downloads?.stoppedLooking ?? [] {
            found.append(Problem(id: "finding:" + title.id, title: title.title + " · Stopped Looking",
                                 detail: [title.facts, title.reason].filter { !$0.isEmpty }.joined(separator: " · "),
                                 symbol: "exclamationmark.triangle.fill"))
        }
        for warning in store.downloads?.warnings ?? [] {
            found.append(Problem(id: warning, title: "Downloads", detail: warning, symbol: "exclamationmark.triangle.fill"))
        }
        if let status = store.services {
            if !status.docker {
                found.append(Problem(id: "docker", title: ServerState.dockerDown.title, detail: ServerParts.shared.has("books") ? "Downloads, requests and books are stopped." : "Downloads and requests are stopped.",
                                     symbol: "shippingbox"))
            }
            for service in status.services where service.running == false || service.health == "unhealthy" || service.problem != nil {
                let part = Part.named(service.id)
                // Not "Stopped" again under "Isn't Running".
                let problem = service.problem.flatMap { ["Stopped", "Not running"].contains($0) ? nil : $0 }
                found.append(Problem(id: service.id, title: service.running == false ? "\(part.name) Isn’t Running" : "\(part.name) Needs Attention",
                                     detail: problem ?? part.product, symbol: part.symbol))
            }
            let failing = (status.indexers ?? []).filter(\.isFailing)
            if !failing.isEmpty {
                found.append(Problem(id: "indexers", title: failing.count == 1 ? "An Indexer Is Failing" : "\(failing.count) Indexers Are Failing",
                                     detail: failing.map(\.name).formatted(.list(type: .and)), symbol: "magnifyingglass"))
            }
        }
        return found
    }

    @ViewBuilder private var attention: some View {
        let problems = problems
        if !problems.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                ShelfHeader("Needs Attention")
                VStack(spacing: 0) {
                    ForEach(problems) { problem in
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: problem.symbol).foregroundStyle(.orange).font(.title3).frame(width: 28)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(problem.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                                Text(problem.detail).font(.footnote).foregroundStyle(.secondary).lineLimit(3)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(14)
                        if problem.id != problems.last?.id { Divider().padding(.leading, 54) }
                    }
                }
                .background(.background.secondary, in: .rect(cornerRadius: 22, style: .continuous))
                .padding(.horizontal)
            }
        }
    }

    // MARK: Continue

    /// A movie or a show's next episode; offline, one on this phone.
    private enum Watching: Identifiable {
        case movie(Library.Movie), episode(Store.UpNext), kept(Downloaded.Title)
        var id: String {
            switch self {
            case .movie(let movie): "movie-\(movie.tmdbId)"
            case .episode(let next): "episode-\(next.id)"
            case .kept(let title): "kept-\(title.id)"
            }
        }
    }

    /// Offline, what is on this phone part way through, by where the person got to here.
    private var watching: [Watching] {
        guard Reach.shared.isOnline else { return Downloaded.shared.partWay.filter { $0.playable.kind != .book }.map(Watching.kept) }
        let movies = (store.library?.movies ?? []).filter { resumePoint($0.viewing) != nil }.map(Watching.movie)
        return movies + store.upNext.map(Watching.episode)
    }

    @ViewBuilder private var continueWatching: some View {
        let items = watching
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                ShelfHeader("Continue Watching")
                Shelf {
                    ForEach(items) { item in
                        switch item {
                        case .movie(let movie):
                            let at = resumePoint(movie.viewing) ?? 0, total = Double(movie.runtime * 60)
                            Button {
                                Task { await Player.shared.play(.movie(movie.tmdbId, picture: movie.picture), fromStart: false) }
                            } label: {
                                WatchCard(backdrop: movie.backdrop, poster: movie.picture, title: movie.title,
                                          subtitle: total > 0 ? length(total - at) + " left" : "", symbol: "film",
                                          progress: total > 0 ? at / total : nil)
                            }
                            .waitsToPlay(over: .movie(movie.tmdbId))
                            .buttonStyle(.plain)
                            .frame(width: 300)
                            .contextMenu { NavigationLink("Go to Movie", value: movie) }
                        case .episode(let next):
                            let episode = next.episode
                            Button {
                                Task { await Player.shared.play(.episode(episode.id, picture: next.show.picture), fromStart: false) }
                            } label: {
                                WatchCard(backdrop: next.show.backdrop, poster: next.show.picture, title: next.show.title,
                                          subtitle: "S\(episode.season) E\(episode.number)"
                                              + (episode.position > 0 ? " · " + length(Double(episode.runtime) - episode.position) + " left" : ""),
                                          symbol: "tv",
                                          progress: episode.position > 0 && episode.runtime > 0 ? episode.position / Double(episode.runtime) : nil)
                            }
                            .waitsToPlay(over: .episode(episode.id))
                            .buttonStyle(.plain)
                            .frame(width: 300)
                            .contextMenu { NavigationLink("Go to Show", value: next.show) }
                        case .kept(let title):
                            // "Slow Horses · S1 E3", as an episode is kept, or a movie's year.
                            let isMovie = title.kept.what == "movie"
                            let split = title.kept.subtitle.range(of: " · ", options: .backwards)
                            let name = isMovie ? title.kept.title : split.map { String(title.kept.subtitle[..<$0.lowerBound]) } ?? title.kept.title
                            let which = isMovie ? "" : split.map { String(title.kept.subtitle[$0.upperBound...]) } ?? ""
                            let backdrop = isMovie ? store.library?.movies?.first { String($0.tmdbId) == title.playable.id }?.backdrop
                                                   : store.library?.shows?.first { $0.title == name }?.backdrop
                            Button {
                                Task { await Player.shared.play(title.playable, fromStart: false) }
                            } label: {
                                WatchCard(backdrop: backdrop, poster: title.picture, title: name,
                                          subtitle: [which, length(title.kept.duration - title.place) + " left"].filter { !$0.isEmpty }
                                              .joined(separator: " · "),
                                          symbol: isMovie ? "film" : "tv", progress: title.place / max(title.kept.duration, 1))
                            }
                            .waitsToPlay(over: title.playable)
                            .buttonStyle(.plain)
                            .frame(width: 300)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var continueListening: some View {
        let downloads = Downloaded.shared
        let books = store.listening
        if !books.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                ShelfHeader("Continue Listening")
                Shelf {
                    ForEach(books) { book in
                        if let audiobook = book.audiobook {
                            Button {
                                Task { await Player.shared.play(.book(audiobook.item, picture: book.picture), fromStart: false) }
                            } label: {
                                PosterCell(picture: book.picture, title: book.title, subtitle: downloads.left(audiobook), symbol: "headphones",
                                           progress: (downloads.resumeAt(audiobook) ?? 0) / max(audiobook.duration, 1), aspect: 1)
                            }
                            .waitsToPlay(over: .book(audiobook.item))
                            .buttonStyle(.plain)
                            .frame(width: 150)
                            .contextMenu { NavigationLink("Go to Book", value: book) }
                        }
                    }
                }
            }
        }
    }

    // MARK: On this iPhone

    /// What is downloaded to this phone, to watch without the server, and what is on its way.
    @ViewBuilder private var onThisDevice: some View {
        let downloads = Downloaded.shared
        let coming = downloads.waiting + downloads.arrivals.map(\.waiting)
        let kept = downloads.titles.sorted { $0.added > $1.added }
        let ebooks = downloads.ebooksAlone
        if !coming.isEmpty || !kept.isEmpty || !ebooks.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                ShelfHeader("On This \(UIDevice.current.model)")
                Shelf {
                    ForEach(coming) { wanted in
                        PosterCell(picture: wanted.picture, title: wanted.title, subtitle: downloads.status(of: wanted),
                                   symbol: wanted.playable.kind.symbol)
                            .frame(width: 128)
                            .contextMenu {
                                Button("Stop Download", systemImage: "stop.circle", role: .destructive) { downloads.cancel(wanted.playable) }
                            }
                    }
                    ForEach(kept) { title in
                        let place = title.place > 0 && title.place < title.kept.duration * 0.9 ? title.place / title.kept.duration : nil
                        Button {
                            Task { await Player.shared.play(title.playable, fromStart: false) }
                        } label: {
                            PosterCell(picture: title.picture, title: title.kept.title, subtitle: title.kept.subtitle,
                                       symbol: title.playable.kind.symbol, progress: place)
                        }
                        .waitsToPlay(over: title.playable)
                        .buttonStyle(.plain)
                        .frame(width: 128)
                        .contextMenu {
                            if place != nil {
                                Button("Play from Beginning", systemImage: "arrow.counterclockwise") {
                                    Task { await Player.shared.play(title.playable, fromStart: true) }
                                }
                            }
                            Button("Remove Download", systemImage: "trash", role: .destructive) { downloads.remove(title) }
                        }
                    }
                    ForEach(ebooks) { book in
                        if let ebook = book.ebook {
                            Button {
                                reading = Reader.Book(ebook: ebook.item, audio: book.audiobook?.item, title: book.title, picture: book.picture)
                            } label: {
                                PosterCell(picture: book.picture, title: book.title, subtitle: book.author, symbol: "book.closed")
                            }
                            .buttonStyle(.plain)
                            .frame(width: 128)
                            .contextMenu {
                                Button("Remove Download", systemImage: "trash", role: .destructive) { Reader.shared.forget(ebook.item) }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: Downloading

    private enum Coming: Identifiable {
        case finding(Finding), server(Download)
        var id: String {
            switch self {
            case .finding(let finding): "finding:" + finding.id
            case .server(let download): "server:" + download.hash
            }
        }
    }

    /// What the server is getting: the titles the selector is finding a copy of, then the
    /// downloads, what is moving first.
    @ViewBuilder private var downloading: some View {
        let going = (store.downloads?.downloads ?? []).filter { $0.isUnfinished && $0.group != .problem }
            .sorted { ($0.group == .active ? 0 : 1, $0.queuePosition) < ($1.group == .active ? 0 : 1, $1.queuePosition) }
        // The title the selector is busy with, the downloads, then the titles waiting their turn or for a copy to turn up.
        let looking = store.downloads?.looking ?? []
        let list = looking.filter(\.isWorking).map(Coming.finding) + going.map(Coming.server)
            + looking.filter { !$0.isWorking }.map(Coming.finding)
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                ShelfHeader("Downloading Now", action: openDownloads)
                VStack(spacing: 0) {
                    ForEach(list.prefix(4)) { item in
                        Group {
                            switch item {
                            case .finding(let finding): FindingRow(finding: finding)
                            case .server(let download): DownloadRow(download: download, picture: store.pictures[download.hash])
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)     // A row with no spinner or bar is as wide.
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        if item.id != list.prefix(4).last?.id { Divider().padding(.leading, 14) }
                    }
                }
                .background(.background.secondary, in: .rect(cornerRadius: 22, style: .continuous))
                .padding(.horizontal)
                if let downloads = store.downloads, downloads.downloadSpeed > 0 {
                    Text("\(speed(downloads.downloadSpeed)) in all · \(fileSize(downloads.freeSpace)) free on \(Helper.serverName)")
                        .font(.footnote).foregroundStyle(.secondary).padding(.horizontal)
                }
            }
        }
    }

    // MARK: Recently added

    private enum Added: Identifiable {
        case movie(Library.Movie), show(Library.Show)
        var id: String {
            switch self {
            case .movie(let movie): "movie-\(movie.tmdbId)"
            case .show(let show): "show-\(show.tvdbId)"
            }
        }
        var added: Double {
            switch self {
            case .movie(let movie): movie.added ?? 0
            case .show(let show): show.added ?? 0
            }
        }
    }

    @ViewBuilder private var recentlyAdded: some View {
        let items = ((store.library?.movies ?? []).map(Added.movie) + (store.library?.shows ?? []).map(Added.show))
            .sorted { $0.added > $1.added }.prefix(16)
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                ShelfHeader("Recently Added")
                Shelf {
                    ForEach(Array(items)) { item in
                        switch item {
                        case .movie(let movie):
                            NavigationLink(value: movie) {
                                PosterCell(picture: movie.picture, title: movie.title, subtitle: movie.year > 0 ? String(movie.year) : "",
                                           symbol: "film")
                            }
                            .buttonStyle(.plain).frame(width: 128)
                        case .show(let show):
                            NavigationLink(value: show) {
                                PosterCell(picture: show.picture, title: show.title, subtitle: "TV Show", symbol: "tv")
                            }
                            .buttonStyle(.plain).frame(width: 128)
                        }
                    }
                }
            }
        }
    }
}

/// A title the person is part way through, as the TV app's Up Next: its backdrop at 16:9 with how far they are along
/// the bottom of it, then its name and what is left.
struct WatchCard: View {
    let backdrop: String?
    let poster: String?
    let title, subtitle, symbol: String
    let progress: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Artwork(id: backdrop.map { "wide:" + $0 } ?? poster, title: title, symbol: symbol, aspect: 16.0 / 9, radius: 12)
                .overlay(alignment: .bottom) {
                    if let progress {
                        Progress(fraction: progress, tint: .white)
                            .padding(.horizontal, 12)
                            .padding(.bottom, 10)
                            .background(alignment: .bottom) {
                                LinearGradient(colors: [.clear, .black.opacity(0.45)], startPoint: .top, endPoint: .bottom)
                                    .frame(height: 44)
                            }
                            .clipShape(.rect(cornerRadius: 12, style: .continuous))
                            .environment(\.colorScheme, .dark)
                    }
                }
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.subheadline.weight(.medium)).lineLimit(1)
                if !subtitle.isEmpty {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}
