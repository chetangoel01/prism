import SwiftUI

/// Movies or TV shows on the iPad, each a tab of its own as on the Mac: the page's title with a filter and an order
/// beside it, then a wall of posters. A poster opens its title's page; holding it offers Play and the rest. Offline,
/// only what is on this iPad.
struct PadLibrary: View {
    /// Which titles show. A show has no place kept for it, so the shows' filter is by genre alone.
    enum Filter: Hashable {
        case all, unwatched, inProgress, fourK, onThisIPad, genre(String)

        func name(_ kind: LibraryScreen.Kind) -> String {
            switch self {
            case .all: kind == .movies ? "All Movies" : "All Shows"
            case .unwatched: "Unwatched"
            case .inProgress: "In Progress"
            case .fourK: "4K"
            case .onThisIPad: "On This iPad"
            case .genre(let genre): genre
            }
        }

        /// What the grid says when nothing matches: "No Unwatched Movies", "Nothing on This iPad".
        func nothing(_ kind: LibraryScreen.Kind) -> String {
            let things = kind == .movies ? "Movies" : "Shows"
            return switch self {
            case .all: "No \(things)"
            case .unwatched: "No Unwatched \(things)"
            case .inProgress: "No \(things) in Progress"
            case .fourK: "No 4K \(things)"
            case .onThisIPad: "Nothing on This iPad"
            case .genre(let genre): "No \(genre) \(things)"
            }
        }
    }

    /// What the grid, the filter and the order need from a movie or a show.
    private struct Item: Identifiable {
        enum Page { case movie(Library.Movie), show(Library.Show) }
        let id: String
        let year, size: Int
        let title: String
        let picture: String?
        let added: Double
        let genres: [String]
        let page: Page
        /// How far through, for a movie part way through.
        let progress: Double?
        let matches: Set<Filter>
    }

    let kind: LibraryScreen.Kind
    @Environment(Store.self) private var store
    @State private var sort = LibraryScreen.Sort.added
    @State private var filter = Filter.all
    @State private var deleting: Deletable?
    @State private var path = NavigationPath()

    private var all: [Item] {
        kind == .movies
            ? (store.library?.movies ?? []).filter { store.isShown($0) }.map { movie in
                let at = resumeAt(movie.viewing, .movie(movie.tmdbId))
                var matches: Set<Filter> = [.all]
                if movie.viewing?.played != true, at == nil { matches.insert(.unwatched) }
                if at != nil { matches.insert(.inProgress) }
                if movie.label == "4K" { matches.insert(.fourK) }
                if Downloaded.shared.state(of: .movie(movie.tmdbId)) == .kept { matches.insert(.onThisIPad) }
                matches.formUnion(movie.genres.map(Filter.genre))
                return Item(id: "movie-\(movie.tmdbId)", year: movie.year, size: movie.size, title: movie.title, picture: movie.picture,
                            added: movie.added ?? 0, genres: movie.genres, page: .movie(movie),
                            progress: at.flatMap { movie.runtime > 0 ? $0 / Double(movie.runtime * 60) : nil }, matches: matches)
            }
            : (store.library?.shows ?? []).filter { store.isShown($0) }.map { show in
                Item(id: "show-\(show.tvdbId)", year: show.year, size: show.size, title: show.title, picture: show.picture,
                     added: show.added ?? 0, genres: show.genres, page: .show(show), progress: nil,
                     matches: Set([Filter.all] + show.genres.map(Filter.genre)))
            }
    }

    /// The genres in use, by name.
    private var genres: [String] { Set(all.flatMap(\.genres)).sorted { $0.localizedStandardCompare($1) == .orderedAscending } }

    /// What the filter leaves on show, in the chosen order: newest first unless the person
    /// picks another, as on the phone.
    private var items: [Item] {
        let shown = all.filter { $0.matches.contains(filter) }
        return switch sort {
        case .added: shown.sorted { $0.added > $1.added }
        case .title: shown.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .year: shown.sorted { $0.year > $1.year }
        case .size: shown.sorted { $0.size > $1.size }
        }
    }

    var body: some View {
        let items = items
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    OfflineNote(margin: PadLook.page)
                    HStack(alignment: .firstTextBaseline, spacing: 24) {
                        Text(kind.title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 12)
                        if !all.isEmpty { menus }
                    }
                    .padding(.horizontal, PadLook.page)
                    PadPosterGrid {
                        ForEach(items) { item in
                            link(item)
                                .contextMenu { menu(item) }
                        }
                    }
                }
                .padding(.vertical, 16)
            }
            .overlay { placeholder(isEmpty: items.isEmpty) }
            .refreshable { await store.pulled("library") { await store.loadLibrary() } }
            .task(id: store.library != nil) { openPreview(items) }
            .onChange(of: genres) { if case .genre(let genre) = filter, !genres.contains(genre) { filter = .all } }
            .deletes($deleting)
            .serverItem()
            .libraryDestinations()
        }
        .environment(\.openTitle) { path.append($0) }
        .pageHistory($path)
    }

    /// The filter and the order, quiet beside the title.
    private var menus: some View {
        HStack(spacing: 24) {
            PadQuietMenu(title: filter.name(kind)) {
                Picker(kind.title, selection: $filter) {
                    Text(Filter.all.name(kind)).tag(Filter.all)
                    if kind == .movies {
                        ForEach([Filter.unwatched, .inProgress, .fourK, .onThisIPad], id: \.self) { Text($0.name(kind)).tag($0) }
                    }
                }
                .pickerStyle(.inline)
                Picker("Genre", selection: $filter) {
                    ForEach(genres, id: \.self) { Text($0).tag(Filter.genre($0)) }
                }
                .pickerStyle(.inline)
            }
            PadQuietMenu(title: sort.rawValue) {
                Picker("Sort By", selection: $sort) {
                    ForEach(LibraryScreen.Sort.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.inline)
            }
        }
    }

    @ViewBuilder private func link(_ item: Item) -> some View {
        let cell = PadPoster(picture: item.picture, title: item.title, subtitle: item.year > 0 ? String(item.year) : "",
                             symbol: kind.symbol, progress: item.progress)
        switch item.page {
        case .movie(let movie): NavigationLink(value: movie) { cell }.buttonStyle(Pressable())
        case .show(let show): NavigationLink(value: show) { cell }.buttonStyle(Pressable())
        }
    }

    @ViewBuilder private func menu(_ item: Item) -> some View {
        switch item.page {
        case .movie(let movie):
            let playable = Playable.movie(movie.tmdbId, picture: movie.picture)
            Button("Play", systemImage: "play.fill") { Task { await Player.shared.play(playable, fromStart: false) } }
            if resumeAt(movie.viewing, playable) != nil {
                Button("Play from Beginning", systemImage: "arrow.counterclockwise") {
                    Task { await Player.shared.play(playable, fromStart: true) }
                }
            }
            Divider()
            DownloadItems(playable: playable, title: movie.title, subtitle: movie.year > 0 ? String(movie.year) : "",
                          choices: movie.choices)
            if Reach.shared.isOnline {
                Divider()
                Button("Delete…", systemImage: "trash", role: .destructive) { deleting = .movie(tmdb: movie.tmdbId) }
            }
        case .show(let show):
            if show.owned > 0 { Button("Play", systemImage: "play.fill") { playNext(of: show, store: store) } }
            if Reach.shared.isOnline {
                Divider()
                Button("Delete…", systemImage: "trash", role: .destructive) { deleting = .show(tvdb: show.tvdbId) }
            }
        }
    }

    /// tests/phone-screens.py: "open:N" opens the Nth poster, as on the phone.
    private func openPreview(_ items: [Item]) {
        guard path.isEmpty, let number = Preview.number("open"), number > 0, let item = items.dropFirst(number - 1).first else { return }
        switch item.page {
        case .movie(let movie): path.append(movie)
        case .show(let show): path.append(show)
        }
    }

    /// Something deliberate whenever there are no posters to show.
    @ViewBuilder private func placeholder(isEmpty: Bool) -> some View {
        let failed = store.library.map { $0.errors.contains(kind.product.lowercased()) } ?? (store.libraryFailure != nil)
        if isEmpty {
            if !Reach.shared.isOnline, filter == .all {
                NothingDownloaded()
            } else if failed, all.isEmpty {
                EmptyScreen(title: "\(kind.product) Isn’t Answering", symbol: "exclamationmark.triangle",
                            message: store.libraryFailure ?? "Check it in Settings.")
            } else if store.library == nil {
                ProgressView()
            } else if all.isEmpty {
                EmptyScreen(title: kind == .movies ? "No Movies Yet" : "No TV Shows Yet", symbol: kind.symbol,
                            message: "Request one, and it shows here once it has downloaded.")
            } else {
                ContentUnavailableView {
                    Label(filter.nothing(kind), systemImage: kind.symbol)
                } actions: {
                    Button(kind == .movies ? "Show All Movies" : "Show All Shows") { filter = .all }.buttonStyle(.glass)
                }
            }
        }
    }
}

/// A choice beside a page's title, quiet until it is opened: what is chosen, and a chevron.
struct PadQuietMenu<Content: View>: View {
    let title: String
    /// Darker, for a filter in use.
    var isSet = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        Menu(content: content) {
            HStack(spacing: 5) {
                Text(title)
                Image(systemName: "chevron.down").font(.footnote.weight(.semibold))
            }
            .font(.body.weight(.medium))
            .foregroundStyle(isSet ? .primary : .secondary)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// Posters about the Mac's size, as many across as fit between the page's margins: seven on an 11-inch iPad held
/// sideways.
struct PadPosterGrid<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 136, maximum: 190), spacing: 20, alignment: .top)],
                  alignment: .leading, spacing: 28) { content() }
            .padding(.horizontal, PadLook.page)
    }
}

/// A poster with its name and year under it, and how far the person got across its foot, as the Mac's.
struct PadPoster: View {
    let picture: String?
    let title, subtitle, symbol: String
    var progress: Double?
    var aspect: CGFloat = 2.0 / 3

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Artwork(id: picture, title: title, symbol: symbol, aspect: aspect)
                .overlay(alignment: .bottom) { if let progress { PictureBar(fraction: progress, radius: 10) } }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.medium)).lineLimit(1)
                if !subtitle.isEmpty { Text(subtitle).font(.footnote).foregroundStyle(.secondary).lineLimit(1) }
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// How far the person got, as a thin white bar across the foot of a picture.
struct PictureBar: View {
    let fraction: Double
    let radius: CGFloat

    var body: some View {
        Progress(fraction: fraction, tint: .white)
            .padding(.horizontal, 10)
            .padding(.bottom, 9)
            .background(alignment: .bottom) {
                LinearGradient(colors: [.clear, .black.opacity(0.4)], startPoint: .top, endPoint: .bottom).frame(height: 36)
            }
            .clipShape(.rect(cornerRadius: radius, style: .continuous))
            .environment(\.colorScheme, .dark)
    }
}
