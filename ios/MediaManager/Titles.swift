import SwiftUI

// Where a Discover title leads, wherever it is shown: its own page once the library has any of it, else the page to ask
// for it. The iPad pushes either on its tab's stack, as the Mac does; the phone asks in a sheet.

/// A title to ask for, whatever the library has of it: a show's other seasons, or the one given.
struct TitleToAsk: Hashable, Identifiable {
    let title: SearchResults.Title
    var season: Int?
    var id: Self { self }
}

/// The tab on show and the pages open on it, for the iPad: its window made as narrow as a phone shows the phone's tabs, and
/// made wide again its own, and either opens where the other was. Nothing here draws anything, so nothing observes it.
final class Places {
    var tab = PadTabs.Section.home
    /// The pages on that tab's stack.
    var path = NavigationPath()
    /// What one layout has up as a sheet and the other pushes: a title to ask for, a book to get or a download's page.
    var sheet: (any Hashable)?
    /// Whose these are, the iPad's own tabs or the phone's. Nothing before one has shown.
    var isWide: Bool?
}

extension EnvironmentValues {
    /// Opens a title on the stack it is shown on: its page in the library, else the one to ask for it.
    @Entry var openTitle: (SearchResults.Title) -> Void = { _ in }
    /// Opens the page to ask for a title even when the library has some of it, for one season when that is given.
    @Entry var requestTitle: (SearchResults.Title, Int?) -> Void = { _, _ in }
    @Entry var places: Places?
}

extension View {
    /// Gives a stack's pages `openTitle` and `requestTitle`, and opens a tapped notification's title on it while its tab is
    /// on show. `chosen` opens once it is set, as a tap on it would, for tests/phone-screens.py.
    func opensTitles(on path: Binding<NavigationPath>, chosen: SearchResults.Title? = nil) -> some View {
        modifier(OpensTitles(path: path, chosen: chosen))
    }
}

private struct OpensTitles: ViewModifier {
    @Binding var path: NavigationPath
    let chosen: SearchResults.Title?
    /// The phone's sheet.
    @State private var asking: TitleToAsk?
    /// A tab not on show keeps its stack, which would take what is meant for the one on show.
    @State private var isOnShow = false
    @Environment(Store.self) private var store
    @Environment(Pad.self) private var pad: Pad?
    @Environment(\.places) private var places

    func body(content: Content) -> some View {
        content
            .environment(\.openTitle) { open($0) }
            .environment(\.requestTitle) { title, season in
                let page = TitleToAsk(title: title, season: season)
                if pad == nil { asking = page } else { path.append(page) }
            }
            .sheet(item: $asking) { RequestSheet(asked: $0) { open($0) } }
            .onChange(of: chosen) { if let chosen { open(chosen) } }
            .onAppear {
                isOnShow = true
                carryOver()
                follow()
            }
            .onDisappear { isOnShow = false }
            .onChange(of: path) { if isOnShow { places?.path = path } }
            .onChange(of: asking) { if isOnShow { places?.sheet = asking } }
            .onChange(of: store.following) { follow() }
    }

    /// The first tab this layout shows takes the pages the other one had open; each tab after it notes its own.
    private func carryOver() {
        guard let places else { return }
        var pages = path
        if let isWide = places.isWide, isWide != (pad != nil) {
            pages = places.path
            if let sheet = places.sheet { pages.append(sheet) }
            withTransaction(\.disablesAnimations, true) { path = pages }
        }
        (places.path, places.sheet, places.isWide) = (pages, nil, pad != nil)
    }

    /// Takes a tapped notification's title, unless it is one another tab or Settings takes.
    private func follow() {
        guard isOnShow, let link = store.following else { return }
        switch link {
        case .title(let title):
            store.followed()
            Task {
                // It may have come since the library was last read, and the phone would ask for it again: so it does nothing
                // when the library can't be read. The iPad's page turns into the title's own by itself.
                if pad == nil, store.movie(title) == nil, store.show(title) == nil {
                    await store.loadLibrary()
                    guard store.libraryFailure == nil else { return }
                }
                open(title)
            }
        case .show(let picture):
            store.followed()
            if let show = store.show(picture: picture) { path.append(show) }
        case .audiobook(let item):
            store.followed()
            if let book = store.books?.books.first(where: { $0.audiobook?.item == item }) { path.append(book) }
        case .download, .server: break
        }
    }

    private func open(_ title: SearchResults.Title) {
        if pad != nil {
            path.append(title)
        } else if let movie = store.movie(title) {
            path.append(movie)
        } else if let show = store.show(title) {
            path.append(show)
        } else {
            asking = TitleToAsk(title: title)
        }
    }
}

extension Store {
    /// The library's own for a Discover title.
    func movie(_ title: SearchResults.Title) -> Library.Movie? {
        title.type == "movie" ? library?.movies?.first { $0.tmdbId == title.id } : nil
    }
    func show(_ title: SearchResults.Title) -> Library.Show? {
        title.type == "tv" ? library?.shows?.first { $0.tmdbId == title.id } : nil
    }
}

/// A title on the iPad's stack: its library page as soon as the library has it, so one that arrives while its page to
/// ask for it is open turns into it. On the phone's stack only where the iPad's window was made that narrow.
struct TitleDestination: View {
    let title: SearchResults.Title
    @Environment(Store.self) private var store

    var body: some View {
        if let movie = store.movie(title) {
            MovieDestination(movie: movie)
        } else if let show = store.show(title) {
            ShowDestination(show: show)
        } else {
            RequestDestination(asked: TitleToAsk(title: title))
        }
    }
}

/// The page to ask for a title, on a stack.
struct RequestDestination: View {
    let asked: TitleToAsk
    @Environment(Pad.self) private var pad: Pad?

    var body: some View {
        if pad != nil { PadRequestPage(title: asked.title, season: asked.season) } else { RequestPage(asked, isFirst: false) }
    }
}

/// Titles like this one, from Discover, at the foot of the phone's pages.
struct MoreLikeThis: View {
    let titles: [SearchResults.Title]
    @Environment(\.openTitle) private var openTitle

    var body: some View {
        if !titles.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                ShelfHeader("More Like This")
                Shelf {
                    ForEach(titles, id: \.self) { title in
                        Button { openTitle(title) } label: {
                            Tile(picture: title.picture, symbol: title.symbol, title: title.title, note: title.year, badge: mark(title.note))
                        }
                        .buttonStyle(.plain)
                        .posterWidth(112)
                    }
                }
            }
        }
    }
}
