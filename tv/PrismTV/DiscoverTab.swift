import SwiftUI

/// Discover: what's trending large at the top, then what the person asked for and rows of titles to ask for, as the
/// iPhone's Discover, for the remote. A title opens its page in the library once the library has it, else the page to
/// ask for it; pressing and holding a movie asks for it at once.
struct DiscoverScreen: View {
    @Environment(Store.self) private var store
    @State private var requests = RequestStore.shared
    @State private var discovery: Discovery?
    @State private var failed = false
    @State private var genres: [Genre] = []
    @State private var path = NavigationPath()
    @State private var browsed = Date.distantPast

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 60) {
                    if let discovery {
                        if !discovery.featured.isEmpty { Featured(titles: Array(discovery.featured.prefix(8)), open: open) }
                        asked
                        TitleShelf(title: "Trending", titles: discovery.trending)
                        charts(discovery.charts ?? [])
                        ForEach(discovery.because) { TitleShelf(title: "Because You Watched \($0.name)", titles: $0.results) }
                        TitleShelf(title: "Coming Soon", titles: discovery.coming, dated: true)
                        TitleShelf(title: "Popular Movies", titles: discovery.movies, more: ExploreChoice())
                        TitleShelf(title: "Popular Shows", titles: discovery.shows, more: ExploreChoice(type: "tv"))
                        services(discovery.services ?? [])
                        browse
                    }
                }
                .padding(.bottom, 80)
            }
            .ignoresSafeArea(edges: [.top, .horizontal])
            .overlay {
                if discovery == nil {
                    if failed {
                        ContentUnavailableView {
                            Label("Couldn’t Load Discover", systemImage: "exclamationmark.triangle")
                        } description: {
                            Text(store.withoutDocker ?? requests.failure ?? "\(Helper.serverName) didn’t answer.")
                        } actions: {
                            Button("Try Again") { Task { await read(again: true) } }
                        }
                    } else {
                        ProgressView()
                    }
                }
            }
            .titleDestinations()
            .task { await requests.load(unlessReadIn: 30) }
            .task { await read() }
            .task { if genres.isEmpty, let found: Genres = try? await Helper.call("genres") { genres = Genre.all(found) } }
        }
        // Over the pages opened from here too: a poster held in Explore or a top list asks for its movie as well.
        .overlay(alignment: .bottom) { QuickRequestNote() }
    }

    /// What the person asked for that isn't all in the library yet, and where each stands.
    @ViewBuilder private var asked: some View {
        let active = requests.active
        if !active.isEmpty {
            Shelf(title: "Your Requests") {
                ForEach(active) { item in
                    let status = item.looking.isEmpty ? item.status ?? "" : "Looking for a copy"
                    if let listed = item.listed {
                        NavigationLink(value: Asked(title: listed)) {
                            PosterCard(picture: item.picture, title: item.title, subtitle: status, symbol: item.symbol)
                        }
                        .buttonStyle(.borderless)
                    } else {
                        Button {} label: { PosterCard(picture: item.picture, title: item.title, subtitle: status, symbol: item.symbol) }
                            .buttonStyle(.borderless)
                    }
                }
            }
        }
    }

    /// IMDb's, Letterboxd's and Rotten Tomatoes' top lists, each a stack of its first posters.
    @ViewBuilder private func charts(_ charts: [ChartSummary]) -> some View {
        if !charts.isEmpty {
            Shelf(title: "Top Lists") {
                ForEach(charts) { chart in
                    NavigationLink(value: chart) { ChartCard(summary: chart) }.buttonStyle(.borderless)
                }
            }
        }
    }

    @ViewBuilder private func services(_ services: [StreamingService]) -> some View {
        if !services.isEmpty {
            Shelf(title: "Streaming Services") {
                ForEach(services) { service in
                    NavigationLink(value: ExploreChoice(service: service)) { NameCard(name: service.name, picture: service.picture) }
                        .buttonStyle(.borderless)
                }
            }
        }
    }

    /// Ways into Explore: the best rated and the newest, then each genre.
    @ViewBuilder private var browse: some View {
        Shelf(title: "Browse") {
            ForEach(BrowseStyle.lists, id: \.0) { name, choice in
                NavigationLink(value: choice) { NameCard(name: name) }.buttonStyle(.borderless)
            }
            ForEach(genres, id: \.self) { genre in
                NavigationLink(value: ExploreChoice(type: genre.movie == nil ? "tv" : "movie", genre: genre)) { NameCard(name: genre.name) }
                    .buttonStyle(.borderless)
            }
        }
    }

    /// A title's page: the library's once it has it, else the one to ask for it, as TitleLink opens.
    private func open(_ title: SearchResults.Title) {
        if let movie = store.movie(title) { path.append(movie) }
        else if let show = store.show(title) { path.append(show) }
        else { path.append(Asked(title: title)) }
    }

    /// The rows, read again once they are a quarter of an hour old.
    private func read(again: Bool = false) async {
        guard again || discovery == nil || browsed.timeIntervalSinceNow < -900 else { return }
        failed = false
        guard let found: Discovery = try? await Helper.call("browse", timeout: 60) else {
            if discovery == nil, !Task.isCancelled { failed = true }
            return
        }
        let first = discovery == nil
        (discovery, browsed) = (found, .now)
        // tests/tv-screens.py: "open:discover" opens the first trending title's page, "open:person" the first of its
        // cast, "open:chart" the first top list and "open:explore" Popular Movies.
        guard first, Preview.isOn else { return }
        switch Preview.word("open") {
        case "discover": if let title = found.trending.first { path.append(Asked(title: title)) }
        case "person":
            guard let title = found.trending.first else { return }
            await Abouts.shared.load(title.type, title.id)
            if let person = Abouts.shared[title.type, title.id]?.cast.first {
                path.append(PersonSummary(id: person.id, name: person.name, knownFor: person.character, picture: person.picture))
            }
        case "chart": if let chart = found.charts?.first { path.append(chart) }
        case "explore": path.append(ExploreChoice())
        default: break
        }
    }
}

/// A title from Discover, for its page to ask for it, even when the library has some of it.
struct Asked: Hashable {
    let title: SearchResults.Title
}

extension Store {
    /// The library's own for a Discover title.
    func movie(_ title: SearchResults.Title) -> Library.Movie? {
        title.type == "movie" ? library?.movies?.first { $0.tmdbId == title.id } : nil
    }

    func show(_ title: SearchResults.Title) -> Library.Show? {
        title.type == "tv" ? library?.shows?.first { $0.tmdbId == title.id } : nil
    }

    func owns(_ title: SearchResults.Title) -> Bool { movie(title) != nil || show(title) != nil }
}

/// Opens a Discover title: its page in the library once the library has any of it, else the page to ask for it.
struct TitleLink<Label: View>: View {
    let title: SearchResults.Title
    @ViewBuilder var label: Label
    @Environment(Store.self) private var store

    var body: some View {
        if let movie = store.movie(title) {
            NavigationLink(value: movie) { label }
        } else if let show = store.show(title) {
            NavigationLink(value: show) { label }
        } else {
            NavigationLink(value: Asked(title: title)) { label }
        }
    }
}

extension View {
    /// The pages Discover's cards open: the library's own, a title to ask for, a person, a top list and Explore.
    func titleDestinations() -> some View {
        libraryDestinations()
            .navigationDestination(for: Asked.self) { AskPage(title: $0.title).screenWide() }
            .navigationDestination(for: PersonSummary.self) { PersonScreen(person: $0).screenWide() }
            .navigationDestination(for: ChartSummary.self) { ChartScreen(summary: $0).screenWide() }
            .navigationDestination(for: ExploreChoice.self) { ExploreScreen(choice: $0).screenWide() }
    }
}

/// A Discover title's poster: its page, the library's once it has the title. Held, a movie is asked for at once and a
/// show opens its page, for its seasons. Its state shows under it: Requested, In your library.
struct TitleCard: View {
    let title: SearchResults.Title
    var dated = false
    @Environment(Store.self) private var store
    @State private var quick = QuickRequests.shared

    private var note: String {
        if quick.isAsked(title) { return "Requested" }
        if dated, !title.coming.isEmpty { return title.coming }
        return title.note.isEmpty ? facts([title.year, title.type == "movie" ? "Movie" : "Show"]) : title.note
    }

    var body: some View {
        TitleLink(title: title) {
            PosterCard(picture: title.picture, title: title.title, subtitle: note, symbol: title.symbol)
        }
        .buttonStyle(.borderless)
        .contextMenu {
            if title.type == "movie", title.canAsk, !quick.isAsked(title), !store.owns(title) {
                Button("Request", systemImage: "plus") { quick.request(title) }
            }
        }
    }
}

/// A row of Discover titles under its name, left out when Seerr gave none. With `more`, its last card opens Explore.
struct TitleShelf: View {
    let title: String
    let titles: [SearchResults.Title]
    var dated = false
    var more: ExploreChoice?

    var body: some View {
        if !titles.isEmpty {
            Shelf(title: title) {
                ForEach(titles, id: \.self) { TitleCard(title: $0, dated: dated) }
                if let more {
                    NavigationLink(value: more) { NameCard(name: "See All", symbol: "chevron.right") }.buttonStyle(.borderless)
                }
            }
        }
    }
}

/// A word on a card the size of a poster's width: a genre, a service, See All.
struct NameCard: View {
    let name: String
    var picture: String?
    var symbol: String?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.quaternary)
            if let picture, let image = Pictures.shared[picture] {
                Image(uiImage: image).resizable().scaledToFit().padding(30)
            } else {
                VStack(spacing: 10) {
                    if let symbol { Image(systemName: symbol).font(.title2) }
                    Text(name).font(.headline).multilineTextAlignment(.center).lineLimit(2).padding(.horizontal, 16)
                }
            }
        }
        .frame(width: TVLook.poster, height: 140)
        .hoverEffect(.highlight)
        .task(id: picture) { if let picture { await Pictures.shared.load(picture) } }
        .accessibilityLabel(name)
    }
}

/// A top list: its first posters fanned, its name under them.
struct ChartCard: View {
    let summary: ChartSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.quaternary)
                HStack(spacing: -70) {
                    ForEach(Array(summary.pictures.prefix(4).enumerated()), id: \.offset) { index, picture in
                        Artwork(id: picture, title: "", symbol: "film", radius: 8)
                            .frame(width: 120)
                            .shadow(color: .black.opacity(0.5), radius: 8, x: 4)
                            .zIndex(Double(10 - index))
                    }
                }
                .padding(.leading, 24)
            }
            .frame(width: TVLook.wide, height: 230)
            .clipShape(.rect(cornerRadius: 12, style: .continuous))
            .hoverEffect(.highlight)
            HStack(spacing: 10) {
                RatingMark(kind: summary.kind, size: 22)
                Text(summary.name).font(.caption).lineLimit(1)
            }
        }
        .frame(width: TVLook.wide, alignment: .leading)
    }
}

/// The trending titles large at the top, one at a time: the next comes every few seconds while Details doesn't have
/// the focus, and with right while it does (left is the sidebar's). Details opens the title's page. One page with its
/// words changing, not a scroll view of pages, which set its content in from the safe area and hid Details below it;
/// and one Details button throughout, so the focus stays on it as the titles change.
private struct Featured: View {
    let titles: [SearchResults.Title]
    let open: (SearchResults.Title) -> Void
    @State private var shown = 0
    @State private var abouts = Abouts.shared
    @FocusState private var isDetailsFocused: Bool

    private var title: SearchResults.Title { titles[min(shown, titles.count - 1)] }
    private var about: TitleAbout? { abouts[title.type, title.id] }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Backdrop(backdrop: title.backdrop ?? about?.backdrop)
                .id(title.id)
                .transition(.opacity)
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Trending").font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                    Text(title.title).font(.system(size: 76, weight: .bold)).lineLimit(2).minimumScaleFactor(0.6)
                    Text(facts([title.year, title.type == "movie" ? "Movie" : "Show", about?.genres.prefix(2).joined(separator: ", ") ?? ""]))
                        .font(.callout).foregroundStyle(.secondary)
                    if let ratings = about?.ratings, ratings.hasScores { RatingsLine(ratings: ratings) }
                    Text(title.summary).font(.callout).lineLimit(3).frame(maxWidth: 900, alignment: .leading)
                }
                .id(title.id)
                .transition(.opacity)
                HStack(spacing: 30) {
                    Button { open(title) } label: { Label("Details", systemImage: "info.circle") }
                        .focused($isDetailsFocused)
                        .onMoveCommand { if $0 == .right { next() } }
                    Spacer()
                    HStack(spacing: 12) {
                        ForEach(0..<titles.count, id: \.self) { dot in
                            Circle().fill(dot == shown ? .white : .white.opacity(0.35)).frame(width: 12, height: 12)
                        }
                    }
                }
                .padding(.top, 12)
            }
            .padding(.horizontal, TVLook.margin)
            .padding(.bottom, 60)
        }
        .frame(height: 860)
        .focusSection()
        .task(id: title.id) { await abouts.load(title.type, title.id) }
        .task(id: "\(shown) \(isDetailsFocused)") {
            guard !isDetailsFocused else { return }
            try? await Task.sleep(for: .seconds(9))
            if !Task.isCancelled, !isDetailsFocused { next() }
        }
    }

    private func next() {
        withAnimation(.easeInOut(duration: 0.5)) { shown = (shown + 1) % titles.count }
    }
}

/// IMDb's, Rotten Tomatoes' and Letterboxd's scores, as words with their marks: a TV opens no web pages.
struct RatingsLine: View {
    let ratings: TitleAbout.Ratings

    var body: some View {
        HStack(spacing: 34) {
            if let score = ratings.imdb?.score { mark(.imdb, score.formatted(.number.precision(.fractionLength(1)))) }
            if let tomatoes = ratings.rottenTomatoes { mark(.tomatoes, "\(tomatoes.critics)%", fresh: tomatoes.critics >= 60) }
            if let score = ratings.letterboxd?.score { mark(.letterboxd, score.formatted(.number.precision(.fractionLength(1)))) }
        }
        .font(.callout.weight(.semibold))
        .monospacedDigit()
    }

    private func mark(_ kind: RatingSource.Kind, _ value: String, fresh: Bool = true) -> some View {
        HStack(spacing: 10) {
            RatingMark(kind: kind, size: 26, fresh: fresh)
            Text(value)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(kind.name) \(value)")
    }
}

/// Undo for a movie asked for from its poster, while it waits out its seconds, then what became of it.
struct QuickRequestNote: View {
    @State private var quick = QuickRequests.shared

    var body: some View {
        Group {
            if let waiting = quick.waiting {
                HStack(spacing: 30) {
                    Text("Requesting \(waiting.title)…").font(.callout)
                    Button("Undo") { quick.undo() }
                }
            } else if let failure = quick.failure {
                HStack(spacing: 30) {
                    Text("\(failure.title) wasn’t requested: \(failure.reason)").font(.callout).lineLimit(2)
                    Button("OK") { quick.failure = nil }
                }
            }
        }
        .padding(.horizontal, 40)
        .padding(.vertical, 24)
        .background(.regularMaterial, in: .capsule)
        .padding(.bottom, 50)
        .opacity(quick.waiting == nil && quick.failure == nil ? 0 : 1)
        .animation(.smooth, value: quick.waiting?.id)
        .focusSection()
    }
}

/// A Discover title's page: its backdrop, what it is, its scores, Request (a show's seasons first), its trailer, the
/// cast and More Like This. A title the library has plays from its own page, which Discover opens instead.
struct AskPage: View {
    let title: SearchResults.Title
    @State private var asking: Asking
    @State private var abouts = Abouts.shared
    @State private var isPickingSeasons = false
    @State private var isTrailerUnopened = false
    /// Request where there's something to ask for, else Go to Movie or Show.
    enum Main { case goTo, request }
    @FocusState private var main: Main?
    @Environment(Store.self) private var store
    @Environment(\.openURL) private var openURL

    init(title: SearchResults.Title) {
        self.title = title
        _asking = State(initialValue: Asking(title))
    }

    private var about: TitleAbout? { abouts[title.type, title.id] }
    private var state: String? { asking.sent ? "Requested" : asking.state }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 60) {
                ZStack(alignment: .bottomLeading) {
                    Backdrop(backdrop: title.backdrop ?? about?.backdrop)
                    VStack(alignment: .leading, spacing: 18) {
                        Text(title.title).font(.system(size: 76, weight: .bold)).lineLimit(2).minimumScaleFactor(0.6)
                        Text(facts([title.year, about?.genres.prefix(2).joined(separator: ", ") ?? "",
                                    (about?.runtime ?? 0) > 0 ? runtime(about?.runtime ?? 0) : "", about?.certification ?? "",
                                    title.type == "tv" ? about?.networks.first ?? "" : ""]))
                            .font(.callout).foregroundStyle(.secondary)
                        if let ratings = about?.ratings, ratings.hasScores { RatingsLine(ratings: ratings) }
                        let summary = asking.details?.summary ?? title.summary
                        if !summary.isEmpty { Text(summary).font(.callout).lineLimit(4).frame(maxWidth: 1000, alignment: .leading) }
                        actions.padding(.top, 12)
                        if !asking.line.isEmpty {
                            Text(asking.line).font(.caption).foregroundStyle(.secondary).frame(maxWidth: 1000, alignment: .leading)
                        }
                        if let streaming = about?.streaming, !streaming.isEmpty {
                            Text("On " + streaming.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, TVLook.margin)
                    .padding(.bottom, 50)
                    .focusSection()
                }
                .frame(height: 1000)
                if let cast = about?.cast, !cast.isEmpty {
                    Shelf(title: "Cast") {
                        ForEach(cast) { person in
                            NavigationLink(value: PersonSummary(id: person.id, name: person.name, knownFor: person.character,
                                                                picture: person.picture)) {
                                PersonCard(name: person.name, detail: person.character, picture: person.picture)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
                TitleShelf(title: "More Like This", titles: about?.more ?? [])
            }
            .padding(.bottom, 80)
        }
        .defaultFocus($main, canAsk || !store.owns(title) ? .request : .goTo)
        .ignoresSafeArea(edges: [.top, .horizontal])
        .sheet(isPresented: $isPickingSeasons) { SeasonsSheet(asking: asking) }
        .alert("Couldn’t Play the Trailer", isPresented: $isTrailerUnopened) {
            Button("OK") {}
        } message: {
            Text("Trailers play in YouTube’s app, from the App Store.")
        }
        .task { await asking.read() }
        .task { await abouts.load(title.type, title.id) }
    }

    /// Whether Request can be pressed: not for what's asked for or in the library already, but for a show's other
    /// seasons.
    private var canAsk: Bool { state == nil || (title.type == "tv" && asking.details?.canRequest == true) }

    @ViewBuilder private var actions: some View {
        HStack(spacing: 30) {
            if store.owns(title) {
                TitleLink(title: title) { Label("Go to \(title.type == "movie" ? "Movie" : "Show")", systemImage: "play.fill") }
                    .focused($main, equals: .goTo)
            }
            if let state, !canAsk {
                // Where it stands, as a button only so the page opens with the focus here, under the title.
                Button {} label: { Label(state, systemImage: mark(state)) }
                    .focused($main, equals: .request)
            } else if title.type == "tv", asking.unread == nil, let details = asking.details, !details.seasons.isEmpty {
                Button { isPickingSeasons = true } label: { Label("Request…", systemImage: "plus") }
                    .disabled(asking.isSending)
                    .focused($main, equals: .request)
            } else {
                // While the page first reads where the title stands, a spinner that can take the focus: a disabled
                // button can't, and the focus would land further down the page.
                let isOpening = asking.details == nil && asking.unread == nil
                Button { if asking.canPress { Task { await asking.press() } } } label: {
                    if asking.isBusy || isOpening {
                        ProgressView()
                    } else {
                        Label(asking.button.name, systemImage: asking.button.symbol)
                    }
                }
                .disabled(!asking.canPress && !isOpening)
                .focused($main, equals: .request)
            }
            if let trailer = about?.trailer {
                Button { openTrailer(trailer) } label: { Label("Trailer", systemImage: "play.rectangle") }
            }
        }
    }

    private func mark(_ state: String) -> String {
        switch state {
        case "In your library": "checkmark"
        case "Partly in your library": "circle.lefthalf.filled"
        case "Requested": "clock"
        default: "nosign"
        }
    }

    /// In YouTube's app; a TV has no web browser.
    private func openTrailer(_ id: String) {
        guard let app = URL(string: "youtube://watch?v=\(id)") else { return }
        openURL(app) { accepted in
            guard !accepted else { return }
            if let page = about?.trailerURL {
                openURL(page) { if !$0 { isTrailerUnopened = true } }
            } else {
                isTrailerUnopened = true
            }
        }
    }
}

/// A show's seasons to ask for, each ticked or not, and Request: one already asked for or in the library stays ticked.
private struct SeasonsSheet: View {
    @Bindable var asking: Asking
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let seasons = asking.details?.seasons {
                    Section {
                        ForEach(seasons) { season in
                            Toggle(isOn: Binding(get: { asking.seasons.contains(season.number) || !season.requestable },
                                                 set: { if $0 { asking.seasons.insert(season.number) } else { asking.seasons.remove(season.number) } })) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Season \(season.number)")
                                    Text(season.requestable ? (season.episodes == 1 ? "1 episode" : "\(season.episodes) episodes")
                                         : "Requested or in your library")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .disabled(!season.requestable || asking.isSending)
                        }
                    }
                    Section {
                        Button {
                            Task {
                                await asking.send()
                                if asking.sent { dismiss() }
                            }
                        } label: {
                            Label(asking.isSending ? "Requesting…" : asking.button.name, systemImage: "plus")
                        }
                        .disabled(!asking.canSend)
                        if !asking.line.isEmpty { Text(asking.line).font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
            .navigationTitle(asking.title.title)
        }
    }
}

/// Someone round, their name and what they played under it.
struct PersonCard: View {
    let name, detail: String
    let picture: String?

    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle().fill(.quaternary)
                if let image = picture.flatMap({ Pictures.shared[$0] }) {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Text(initials).font(.title2.bold()).foregroundStyle(.secondary)
                }
            }
            .frame(width: 200, height: 200)
            .clipShape(.circle)
            .hoverEffect(.highlight)
            VStack(spacing: 2) {
                Text(name).font(.caption).lineLimit(1)
                if !detail.isEmpty { Text(detail).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
            }
        }
        .frame(width: 220)
        .task(id: picture) { if let picture { await Pictures.shared.load(picture) } }
    }

    private var initials: String { name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined() }
}

/// A person's page: their picture and biography, then what they're known for.
struct PersonScreen: View {
    let person: PersonSummary
    @State private var details: PersonDetails?
    @State private var failure: String?
    @State private var isReadingAll = false
    @FocusState private var isBiographyFocused: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 60) {
                HStack(alignment: .top, spacing: 60) {
                    Artwork(id: details?.picture ?? person.picture, title: details?.name ?? person.name, symbol: "person", radius: 16)
                        .frame(width: 260)
                    VStack(alignment: .leading, spacing: 16) {
                        // As TMDB has it, once read: the cast card's spelling may differ.
                        Text(details.map { $0.name.isEmpty ? person.name : $0.name } ?? person.name).font(.system(size: 64, weight: .bold))
                        if let details {
                            let born = (try? Date(details.born, strategy: .iso8601.year().month().day()))?
                                .formatted(Date.FormatStyle(timeZone: .gmt).year().month(.wide).day())
                            Text(facts([details.department, born.map { "Born \($0)" } ?? "", details.place]))
                                .font(.callout).foregroundStyle(.secondary)
                            if !details.biography.isEmpty {
                                // The page opens on it, so the person's name and picture show first; it opens the
                                // whole of a biography cut short, as Apple's TV app opens a description.
                                Button { isReadingAll = true } label: {
                                    Text(details.biography).font(.callout).lineLimit(6).multilineTextAlignment(.leading)
                                        .padding(.vertical, 12).padding(.horizontal, 20)
                                }
                                .buttonStyle(.plain)
                                .focused($isBiographyFocused)
                                .padding(.horizontal, -20)
                                // Room for it to grow when focused, clear of the line above.
                                .padding(.top, 14)
                            }
                        } else if let failure {
                            Text(failure).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: 1200, alignment: .leading)
                }
                .focusSection()
                .padding(.horizontal, TVLook.margin)
                .padding(.top, 40)
                if let details {
                    TitleShelf(title: "Known For", titles: details.cast)
                    TitleShelf(title: "Directed", titles: details.directing)
                } else if failure == nil {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
            .padding(.bottom, 80)
        }
        .defaultFocus($isBiographyFocused, true)
        .sheet(isPresented: $isReadingAll) {
            ScrollView {
                VStack(alignment: .leading, spacing: 30) {
                    Text(details?.name ?? person.name).font(.title2.bold())
                    // Each paragraph takes the focus in turn, so down scrolls through a long one.
                    let paragraphs = (details?.biography ?? "").components(separatedBy: "\n").filter { !$0.isEmpty }
                    ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, paragraph in
                        Text(paragraph).font(.callout).focusable()
                    }
                }
                .frame(maxWidth: 1300, alignment: .leading)
                .padding(60)
            }
        }
        .task {
            guard details == nil else { return }
            failure = nil
            do {
                details = try await Helper.call("person", ["id": person.id], timeout: 60)
            } catch where !(error is CancellationError) {
                failure = error.localizedDescription
            } catch {}
        }
    }
}

/// A grid of Discover titles, six to a row.
private struct TitleWall: View {
    let titles: [SearchResults.Title]
    /// Each card that shows; the last few ask for the next page.
    var showing: (SearchResults.Title) -> Void = { _ in }

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(TVLook.poster), spacing: TVLook.gap), count: 6), alignment: .leading,
                  spacing: 60) {
            ForEach(titles, id: \.self) { title in
                TitleCard(title: title).onAppear { showing(title) }
            }
        }
        .padding(.horizontal, TVLook.margin)
    }
}

/// One of IMDb's, Letterboxd's or Rotten Tomatoes' top lists, in its order.
struct ChartScreen: View {
    let summary: ChartSummary
    @State private var charting: Charting

    init(summary: ChartSummary) {
        self.summary = summary
        _charting = State(initialValue: Charting(summary))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 18) {
                        RatingMark(kind: summary.kind, size: 44)
                        Text(summary.name).font(.title2.bold())
                    }
                    Text(charting.detail).font(.callout).foregroundStyle(.secondary)
                }
                .padding(.horizontal, TVLook.margin)
                if let chart = charting.chart { TitleWall(titles: chart.results) }
            }
            .padding(.vertical, 40)
        }
        .overlay {
            if charting.chart == nil {
                if let failure = charting.failure {
                    ContentUnavailableView("Couldn’t Load This List", systemImage: "exclamationmark.triangle", description: Text(failure))
                } else {
                    ProgressView()
                }
            }
        }
        .task { await charting.load() }
    }
}

/// Movies or shows by popularity, rating or date, a genre's or a service's, a page at a time as the remote reaches the
/// end. Movies and Shows switch at the top.
struct ExploreScreen: View {
    @State private var exploring: Exploring

    init(choice: ExploreChoice) {
        _exploring = State(initialValue: Exploring(choice))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                HStack(spacing: 30) {
                    Text(exploring.choice.title).font(.title2.bold())
                    Spacer()
                    Picker("Kind", selection: Binding(get: { exploring.choice.type }, set: { exploring.choice = exploring.choice.of($0) })) {
                        Text("Movies").tag("movie")
                        Text("Shows").tag("tv")
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 500)
                    .disabled(exploring.choice.genre.map { $0.movie == nil || $0.tv == nil } ?? false)
                }
                .padding(.horizontal, TVLook.margin)
                .focusSection()
                TitleWall(titles: exploring.titles) { title in
                    // The last row: the next page.
                    if let index = exploring.titles.firstIndex(of: title), index >= exploring.titles.count - 12, exploring.hasMore {
                        Task { await exploring.more() }
                    }
                }
                if exploring.isLoading, !exploring.titles.isEmpty { ProgressView().frame(maxWidth: .infinity) }
            }
            .padding(.vertical, 40)
        }
        .overlay {
            if exploring.titles.isEmpty {
                if let failure = exploring.failure {
                    ContentUnavailableView("Couldn’t Load These", systemImage: "exclamationmark.triangle", description: Text(failure))
                } else if exploring.isLoading || exploring.page == 0 {
                    ProgressView()
                } else {
                    ContentUnavailableView("Nothing Here", systemImage: "film")
                }
            }
        }
        .task { await exploring.start() }
    }
}
