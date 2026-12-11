import SwiftUI

// Discover's ways in beyond its rows, as the phone has them: Explore, every movie or show narrowed by genre, decade,
// score, streaming service and language; the top lists from IMDb, Letterboxd and Rotten Tomatoes; and the streaming
// services to browse by.

/// Movies or shows for one choice, with the choices along the top and more coming as the person scrolls.
struct ExplorePage: View {
    let refresh: Int
    let choose: (SearchResults.Title) -> Void
    @State private var model: Exploring

    init(choice: ExploreChoice, services: [StreamingService], refresh: Int, choose: @escaping (SearchResults.Title) -> Void) {
        _model = State(initialValue: Exploring(choice, services: services))
        (self.refresh, self.choose) = (refresh, choose)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                ExploreBar(model: model)
                PosterGrid {
                    ForEach(model.titles, id: \.self) { DiscoverTile(title: $0, choose: choose) }
                }
                if !model.titles.isEmpty { footer }
            }
            .padding([.horizontal, .bottom], Look.page)
            .padding(.top, Look.page / 2)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .overlay { if model.titles.isEmpty { empty.padding(.top, 60) } }
        .overlay(alignment: .bottom) { QuickRequestBar() }
        .navigationTitle(model.choice.title)
        .task {
            await model.start()
            // tests/screens.py: "filters:set" narrows it by the longest genre name, a decade, a rating and a language.
            if Preview.word("filters") != nil, let genre = model.choosableGenres.max(by: { $0.name.count < $1.name.count }) {
                var narrowed = model.choice
                (narrowed.genre, narrowed.decade, narrowed.rating, narrowed.language) = (genre, 1990, 7, "fr")
                model.choice = narrowed
            }
        }
    }

    /// More as the bottom comes into view, read again each time a page arrives while it is still in view.
    @ViewBuilder private var footer: some View {
        if model.hasMore {
            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 20)
                .task(id: model.page) { await model.more() }
        } else if model.failure != nil {
            Button("Try Again") { Task { await model.retry() } }.frame(maxWidth: .infinity).padding(.vertical, 20)
        }
    }

    @ViewBuilder private var empty: some View {
        if let failure = model.failure {
            ContentUnavailableView {
                Label("Couldn’t Load These", systemImage: "exclamationmark.triangle")
            } description: {
                Text(failure)
            } actions: {
                Button("Try Again") { Task { await model.retry() } }
            }
        } else if model.isLoading || model.page == 0 {
            ProgressView().controlSize(.large)
        } else {
            ContentUnavailableView("Nothing Matches", systemImage: "line.3.horizontal.decrease.circle",
                                   description: Text("Try fewer filters."))
        }
    }
}

/// The page's title, as Movies and Books have theirs, then its choices as quiet menus on one line that wraps in a narrow
/// window: Movies or Shows, the order, then each filter. One in use says what it is set to, and is darker.
private struct ExploreBar: View {
    @Bindable var model: Exploring

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Explore").font(.system(size: 30, weight: .bold)).accessibilityAddTraits(.isHeader)
            Flow {
                QuietMenu(title: model.choice.type == "movie" ? "Movies" : "Shows") {
                    Picker("Show", selection: Binding(get: { model.choice.type }, set: { model.choice = model.choice.of($0) })) {
                        Text("Movies").tag("movie")
                        Text("Shows").tag("tv")
                    }
                    .pickerStyle(.inline)
                }
                QuietMenu(title: model.choice.order.name) {
                    Picker("Order", selection: $model.choice.order) {
                        ForEach(ExploreChoice.Order.allCases) { Text($0.name).tag($0) }
                    }
                    .pickerStyle(.inline)
                }
                QuietMenu(title: model.choice.genre?.name ?? "Any Genre", isSet: model.choice.genre != nil) {
                    Picker("Genre", selection: $model.choice.genre) {
                        Text("Any Genre").tag(Genre?.none)
                        Divider()
                        ForEach(model.choosableGenres, id: \.self) { Text($0.name).tag(Optional($0)) }
                    }
                    .pickerStyle(.inline)
                }
                QuietMenu(title: model.choice.decade.map { "\(String($0))s" } ?? "Any Decade", isSet: model.choice.decade != nil) {
                    Picker("Decade", selection: $model.choice.decade) {
                        Text("Any Decade").tag(Int?.none)
                        Divider()
                        ForEach(ExploreChoice.decades, id: \.self) { Text("\(String($0))s").tag(Optional($0)) }
                    }
                    .pickerStyle(.inline)
                }
                QuietMenu(title: model.choice.rating.map { "\($0) and Up" } ?? "Any Rating", isSet: model.choice.rating != nil) {
                    Picker("Rating", selection: $model.choice.rating) {
                        Text("Any Rating").tag(Int?.none)
                        Divider()
                        ForEach(ExploreChoice.ratings, id: \.self) { Text("\($0) and Up").tag(Optional($0)) }
                    }
                    .pickerStyle(.inline)
                }
                if !model.services.isEmpty || model.choice.service != nil {
                    QuietMenu(title: model.choice.service?.name ?? "Any Service", isSet: model.choice.service != nil) {
                        Picker("Streaming On", selection: $model.choice.service) {
                            Text("Any Service").tag(StreamingService?.none)
                            Divider()
                            ForEach(model.services) { Text($0.name).tag(Optional($0)) }
                        }
                        .pickerStyle(.inline)
                    }
                }
                QuietMenu(title: model.choice.language.map(ExploreChoice.languageName) ?? "Any Language",
                          isSet: model.choice.language != nil) {
                    Picker("Language", selection: $model.choice.language) {
                        Text("Any Language").tag(String?.none)
                        Divider()
                        ForEach(ExploreChoice.languages, id: \.self) { Text(ExploreChoice.languageName($0)).tag(Optional($0)) }
                    }
                    .pickerStyle(.inline)
                }
                if model.choice.isNarrowed {
                    Button("Clear") {
                        var cleared = ExploreChoice()
                        (cleared.type, cleared.order) = (model.choice.type, model.choice.order)
                        model.choice = cleared
                    }
                    .buttonStyle(QuietLink(size: 15))
                }
            }
        }
    }
}

/// One top list in its order: its place, poster, year and state on each row, with + to ask for a movie.
struct ChartPage: View {
    let choose: (SearchResults.Title) -> Void
    @State private var model: Charting
    @State private var hidesOwned = false
    @State private var position = ScrollPosition(edge: .top)
    /// The screens tests' words were acted on: the list reads itself again each time a page closes over it.
    @State private var previewed = false
    @Environment(\.openURL) private var openURL
    @Environment(Store.self) private var store

    init(summary: ChartSummary, choose: @escaping (SearchResults.Title) -> Void) {
        _model = State(initialValue: Charting(summary))
        self.choose = choose
    }

    private var shown: [SearchResults.Title] {
        (model.chart?.results ?? []).filter { !hidesOwned || ![4, 5].contains($0.status) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 16) {
                    RatingMark(kind: model.summary.kind, size: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.summary.name).font(.largeTitle.bold())
                        Text(model.detail).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("Hide Ones in Your Library", isOn: $hidesOwned).toggleStyle(.checkbox)
                    if let page = model.page {
                        Button("Open the List", systemImage: "arrow.up.forward.square") { openURL(page) }
                    }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 380), spacing: 28, alignment: .top)], spacing: 4) {
                    if model.chart == nil, model.failure == nil {
                        ForEach(0..<10, id: \.self) { _ in ChartRowPlaceholder() }
                    } else {
                        ForEach(shown, id: \.self) { ChartRow(title: $0, choose: choose) }
                    }
                }
            }
            .padding(Look.page)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .scrollPosition($position)
        .overlay { if model.chart == nil, model.failure != nil { Placeholder(isLoading: false, failure: model.failure) } }
        .animation(Motion.appear, value: model.chart == nil)
        .overlay(alignment: .bottom) { QuickRequestBar() }
        .navigationTitle(model.summary.name)
        .animation(Motion.layout, value: hidesOwned)
        .task(id: store.reloads) {     // Refresh, and Couldn't Load's Try Again, read it again.
            await model.load()
            await preview()
        }
    }

    /// tests/screens.py: "row:11" brings the list's 11th movie into view. "send:plus" then asks for it as its + does,
    /// and "send:sheet" opens its page, where Request is pressed for it, and comes back.
    private func preview() async {
        guard !previewed, let n = Preview.number("row"), shown.indices.contains(n - 1) else { return }
        previewed = true
        let title = shown[n - 1]
        try? await Task.sleep(for: .seconds(0.5))
        position.scrollTo(id: title, anchor: .center)
        try? await Task.sleep(for: .seconds(0.5))
        switch Preview.word("send") {
        case "plus": QuickRequests.shared.request(title)
        case "sheet": choose(title)
        default: break
        }
    }
}

/// A top list's row while the list comes, in the row's own shape: its place's width, its poster and two lines.
private struct ChartRowPlaceholder: View {
    var body: some View {
        HStack(spacing: 14) {
            Color.clear.frame(width: 40, height: 1)
            RoundedRectangle(cornerRadius: Picture.radius(56), style: .continuous).fill(.quaternary).frame(width: 56, height: 84)
            PendingLines(widths: [180, 60], tops: [0, 3], line: 18)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .accessibilityHidden(true)
    }
}

/// A top list's row: its place, poster, name, year, Tomatometer and state, with + to ask for a movie.
private struct ChartRow: View {
    let title: SearchResults.Title
    let choose: (SearchResults.Title) -> Void
    @State private var requests = QuickRequests.shared
    @State private var isHovered = false

    var body: some View {
        let asked = requests.isAsked(title)
        let state = asked ? "Requested" : title.note
        HStack(spacing: 14) {
            Text(title.rank.map(String.init) ?? "")
                .font(.title2.weight(.bold)).monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(minWidth: 40, alignment: .trailing)
            Picture(id: title.picture, title: title.title, symbol: title.symbol, width: 56)
            VStack(alignment: .leading, spacing: 3) {
                Text(title.title).font(.headline).lineLimit(2)
                HStack(spacing: 6) {
                    Text(title.year)
                    if let score = title.tomatometer {
                        RatingMark(kind: .tomatoes, size: 13, fresh: score >= 60)
                        Text("\(score)%")
                    }
                }
                .foregroundStyle(.secondary)
                if let symbol = mark(state) {
                    Label(state, systemImage: symbol).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if title.canAsk, !asked {
                PosterButton(title: "Request", symbol: "plus") { requests.request(title) }
                    .opacity(isHovered ? 1 : 0.6)
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .background(Color.primary.opacity(isHovered ? 0.06 : 0), in: .rect(cornerRadius: 10))
        .contentShape(.rect)
        .onTapGesture { choose(title) }
        .onHover { isHovered = $0 }
        .help([title.title, title.summary].filter { !$0.isEmpty }.joined(separator: "\n"))
        .contextMenu {
            Button("Request", systemImage: "plus") { requests.request(title) }.disabled(!title.canAsk || asked)
            Button("Show Details", systemImage: "info.circle") { choose(title) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { choose(title) }
        .animation(Motion.hover, value: isHovered)
        .animation(Motion.layout, value: asked)
    }
}

/// A streaming service to browse by: its logo with its name under it.
struct ServiceTile: View {
    let service: StreamingService

    var body: some View {
        VStack(spacing: 8) {
            ServiceLogo(service: service, size: 92)
            Text(service.name).font(.callout).lineLimit(1).minimumScaleFactor(0.8).foregroundStyle(.secondary)
        }
        .frame(width: 100)
        .contentShape(.rect)
    }
}

/// A streaming service's logo, or its name on a tile when there is none. Settings' rows have it as their icon.
struct ServiceLogo: View {
    let service: StreamingService
    let size: CGFloat

    var body: some View {
        let corner = size * 0.22
        ZStack {
            RoundedRectangle(cornerRadius: corner, style: .continuous).fill(.quaternary)
            if let image = service.picture.flatMap({ Pictures.shared.images[$0] }) {
                Image(nsImage: image).resizable().scaledToFill().transition(.opacity)
            } else if size >= 92 {
                Text(service.name).font(.headline).multilineTextAlignment(.center).padding(8).minimumScaleFactor(0.7)
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: corner, style: .continuous))
        // An edge for a logo as dark as the window, as Netflix's is in dark mode.
        .overlay { RoundedRectangle(cornerRadius: corner, style: .continuous).strokeBorder(.separator, lineWidth: 0.5) }
        .accessibilityHidden(true)
        .task(id: service.picture) { if let picture = service.picture { await Pictures.shared.load(picture) } }
        .animation(Motion.appear, value: service.picture.flatMap { Pictures.shared.images[$0] } != nil)
    }
}

/// A way into Explore as a card, as the phone's Browse has them: one quiet colour, its symbol in the top corner and
/// its name at the bottom. No buttons on it: under the pointer it lifts, and a click opens it.
struct BrowseCard: View {
    let name: String
    /// Quieter, on its top left: the years a top list spans.
    var note = ""
    /// A movie genre's, unless a book's is given.
    var style: BrowseStyle?
    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Written out, as the private state would make the one Swift writes private to this file.
    init(name: String, note: String = "", style: BrowseStyle? = nil) { (self.name, self.note, self.style) = (name, note, style) }

    var body: some View {
        let style = style ?? BrowseStyle.of(name)
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        LinearGradient(colors: [style.top, style.bottom], startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay(alignment: .topLeading) {
                if !note.isEmpty {
                    Text(note)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white.opacity(0.8))
                        .monospacedDigit()
                        .padding(.top, 15)
                        .padding(.leading, 16)
                }
            }
            .overlay(alignment: .topTrailing) {
                Image(systemName: style.symbol)
                    .font(.system(size: 24))
                    .foregroundStyle(.white.opacity(0.92))
                    // One flat outline in both looks: some symbols (face.smiling) fill in dark mode, and some (tv) tint
                    // a layer of their own.
                    .symbolRenderingMode(.monochrome)
                    .environment(\.colorScheme, .light)
                    .padding(.top, 15)
                    .padding(.trailing, 16)
                    .accessibilityHidden(true)
            }
            .overlay(alignment: .bottomLeading) {
                Text(name)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 14)
            }
            .frame(height: 104)
            .clipShape(shape)
            .shadow(color: .black.opacity(isHovered ? 0.22 : 0), radius: 10, y: 6)
            .scaleEffect(isHovered && !reduceMotion ? 1.02 : 1)
            .contentShape(shape)
            .onHover { isHovered = $0 }
            .animation(Motion.hover, value: isHovered)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel([name, note].filter { !$0.isEmpty }.joined(separator: ", "))
    }
}
