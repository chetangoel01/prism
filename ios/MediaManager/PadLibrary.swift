import SwiftUI

/// Movies or TV shows on the iPad, each a tab of its own as on the Mac: the page's title with a filter and an order
/// beside it, then a wall of posters. A poster opens its title's page; holding it offers Play and the rest.
struct PadLibrary: View {
    /// What the grid, the filter and the order need from a movie or a show.
    private struct Item: Identifiable {
        enum Page { case movie(Library.Movie), show(Library.Show) }
        let id: String
        let year, size: Int
        let title: String
        let picture: String?
        let added: Double
        let page: Page
        /// How far through, for a movie part way through, and whether it has been watched.
        let progress: Double?
        var isWatched = false
        let matches: Set<LibraryOrder.Filter>

        var deletable: Deletable {
            switch page {
            case .movie(let movie): .movie(tmdb: movie.tmdbId)
            case .show(let show): .show(tvdb: show.tvdbId)
            }
        }
    }

    let kind: LibraryKind
    @Environment(Store.self) private var store
    @State private var path = NavigationPath()
    @State private var position = ScrollPosition()

    private var order: LibraryOrder { .of(kind) }

    private var all: [Item] {
        kind == .movies
            ? (store.library?.movies ?? []).map { movie in
                Item(id: "movie-\(movie.tmdbId)", year: movie.year, size: movie.size, title: movie.title, picture: movie.picture,
                     added: movie.added ?? 0, page: .movie(movie),
                     progress: resumePoint(movie.viewing).flatMap { movie.runtime > 0 ? $0 / Double(movie.runtime * 60) : nil },
                     isWatched: movie.isWatched, matches: movie.filters)
            }
            : (store.library?.shows ?? []).map { show in
                Item(id: "show-\(show.tvdbId)", year: show.year, size: show.size, title: show.title, picture: show.picture,
                     added: show.added ?? 0, page: .show(show), progress: nil, matches: show.filters)
            }
    }

    private var genres: [String] { store.library?.genres(kind) ?? [] }
    /// The person's own videos, under the movies.
    private var videos: [Library.Video] { kind == .movies ? store.library?.videos ?? [] : [] }

    /// What the filter leaves on show, in the chosen order: newest first unless the person
    /// picks another, as on the phone.
    private var items: [Item] {
        let filter = order.filter
        let shown = all.filter { $0.matches.contains(filter) }
        return switch order.sort {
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
                    HStack(alignment: .firstTextBaseline, spacing: 24) {
                        Text(kind.title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 12)
                        if !all.isEmpty { menus }
                    }
                    .padding(.horizontal, PadLook.page)
                    if !all.isEmpty { LastList(kind: kind).padding(.horizontal, PadLook.page) }
                    PadPosterGrid {
                        ForEach(items) { item in
                            link(item)
                                .contextMenu(deleting: item.deletable) { menu(item) }
                        }
                    }
                    HomeVideosShelf(videos: videos, width: 360, spacing: 20, margin: PadLook.page)
                        .padding(.top, items.isEmpty ? 0 : 12)
                }
                .padding(.vertical, 16)
            }
            .scrollPosition($position)
            .overlay { placeholder(isEmpty: items.isEmpty && videos.isEmpty) }
            .refreshable { await store.pulled("library") { await store.loadLibrary() } }
            .task(id: store.library != nil) { openPreview(items) }
            .task(id: store.library != nil) {
                // tests/phone-screens.py: "scroll:end" shows the foot of the movies, their Home Videos.
                guard store.library != nil, Preview.word("scroll") == "end" else { return }
                try? await Task.sleep(for: .seconds(1))
                position.scrollTo(edge: .bottom)
            }
            .onChange(of: genres, initial: true) { order.drop(unless: genres) }
            .serverItem()
            .libraryDestinations()
        }
        .opensTitles(on: $path)
        .pageHistory($path)
    }

    /// The filter and the order, quiet beside the title.
    private var menus: some View {
        HStack(spacing: 24) {
            PadQuietMenu(title: order.filter.name(kind)) { LibraryFilterPicker(kind: kind, genres: genres, order: order) }
            PadQuietMenu(title: order.sort.rawValue) { LibrarySortPicker(order: order) }
        }
    }

    @ViewBuilder private func link(_ item: Item) -> some View {
        let cell = PadPoster(picture: item.picture, title: item.title, subtitle: item.year > 0 ? String(item.year) : "",
                             symbol: kind.symbol, progress: item.progress, isWatched: item.isWatched)
        switch item.page {
        case .movie(let movie): NavigationLink(value: movie) { cell }.buttonStyle(Pressable())
        case .show(let show): NavigationLink(value: show) { cell }.buttonStyle(Pressable())
        }
    }

    @ViewBuilder private func menu(_ item: Item) -> some View {
        switch item.page {
        case .movie(let movie):
            let playable = Playable.movie(movie.tmdbId, picture: movie.picture)
            if movie.canPlay {
                Button("Play", systemImage: "play.fill") { Task { await Player.shared.play(playable, fromStart: false) } }
                if resumePoint(movie.viewing) != nil {
                    Button("Play from Beginning", systemImage: "arrow.counterclockwise") {
                        Task { await Player.shared.play(playable, fromStart: true) }
                    }
                }
                Divider()
            }
            WatchedItems(playable: playable, viewing: movie.viewing)
            DownloadItems(playable: playable, title: movie.title, subtitle: movie.year > 0 ? String(movie.year) : "",
                          choices: movie.choices)
        case .show(let show):
            if show.owned > 0 { Button("Play", systemImage: "play.fill") { playNext(of: show, store: store) } }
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
        let failed = store.library.map { $0.errors.contains(kind.source) } ?? (store.libraryFailure != nil)
        if isEmpty {
            if failed, all.isEmpty {
                EmptyScreen(notAnswering: kind.product, failure: store.libraryFailure, store: store)
            } else if store.library == nil {
                ProgressView()
            } else if all.isEmpty {
                EmptyScreen(title: kind == .movies ? "No Movies Yet" : "No TV Shows Yet", symbol: kind.symbol,
                            message: "Request one, and it shows here once it has downloaded.")
            } else {
                ContentUnavailableView {
                    Label(order.filter.nothing(kind), systemImage: kind.symbol)
                } actions: {
                    Button(kind == .movies ? "Show All Movies" : "Show All Shows") { order.filter = .all }.buttonStyle(.glass)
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
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        // A quarter wider at the largest text sizes, as in a row, for names that can be read.
        let wider = size.isAccessibilitySize ? 1.25 : 1
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 136 * wider, maximum: 190 * wider), spacing: 20, alignment: .top)],
                  alignment: .leading, spacing: 28) { content() }
            .padding(.horizontal, PadLook.page)
    }
}

/// A poster with its name and year under it, and how far the person got across its foot, as the Mac's.
struct PadPoster: View {
    let picture: String?
    let title, subtitle, symbol: String
    var progress: Double?
    var isWatched = false
    var aspect: CGFloat = 2.0 / 3

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Artwork(id: picture, title: title, symbol: symbol, aspect: aspect)
                .overlay(alignment: .bottom) { if let progress { PictureBar(fraction: progress, radius: 10) } }
                .overlay(alignment: .topTrailing) { if isWatched { WatchedTick().padding(6) } }
            PosterWords(title: title, note: subtitle, titleFont: .subheadline.weight(.medium), noteFont: .footnote, spacing: 2)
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
