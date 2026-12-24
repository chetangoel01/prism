import SwiftUI

/// A movie, a show or a book in the library that a search found: on the iPad's search tab, and above what Discover finds on
/// the phone.
struct Owned: Identifiable {
    enum Page { case movie(Library.Movie), show(Library.Show), book(BookLibrary.Book) }
    let id, title, subtitle, symbol: String
    let picture: String?
    let added: Double
    let page: Page
    /// "movie-438631", or "tv-the war of the worlds" for a show Sonarr has no TMDB number for: how Discover would list it.
    var discover: [String] = []
}

extension Store {
    /// The movies and shows, then the books, whose title has every word typed, each the last added first.
    func owned(matching typed: String) -> [Owned] {
        let wanted = words(typed).split(separator: " ")
        guard !wanted.isEmpty else { return [] }
        let matches = { (title: String) in
            let text = " " + words(title)
            return wanted.allSatisfy { text.contains(" " + $0) }
        }
        let movies = (library?.movies ?? []).filter { matches($0.title) }.map { movie in
            Owned(id: "movie-\(movie.tmdbId)", title: movie.title, subtitle: movie.year > 0 ? String(movie.year) : "", symbol: "film",
                  picture: movie.picture, added: movie.added ?? 0, page: .movie(movie), discover: ["movie-\(movie.tmdbId)"])
        }
        let shows = (library?.shows ?? []).filter { matches($0.title) }.map { show in
            Owned(id: "show-\(show.tvdbId)", title: show.title, subtitle: show.year > 0 ? String(show.year) : "", symbol: "tv",
                  picture: show.picture, added: show.added ?? 0, page: .show(show),
                  discover: [show.tmdbId.map { "tv-\($0)" }, "tv-" + show.title.lowercased()].compactMap(\.self))
        }
        let books = (books?.books ?? []).filter { matches($0.title) }.map { book in
            Owned(id: "book-\(book.id)", title: book.title, subtitle: book.author, symbol: "book.closed", picture: book.picture,
                  added: book.added, page: .book(book))
        }
        return (movies + shows).sorted { $0.added > $1.added } + books.sorted { $0.added > $1.added }
    }
}

/// Lower case, without accents, and with anything but letters and digits as a space: "Spider-Man" as "spider man".
private func words(_ text: String) -> String {
    text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        .replacing(/[^\p{L}\p{N}]+/, with: " ")
        .trimmingCharacters(in: .whitespaces)
}

extension [SearchResults.Title] {
    /// What Discover found, without what the search lists above it.
    func without(_ owned: [Owned]) -> Self {
        let shown = Set(owned.flatMap(\.discover))
        return filter { !shown.contains("\($0.type)-\($0.id)") && !($0.type == "tv" && shown.contains("tv-" + $0.title.lowercased())) }
    }
}

/// One of them in a grid of posters; a tap opens its page.
struct OwnedPoster: View {
    let item: Owned
    @Environment(Pad.self) private var pad: Pad?

    var body: some View {
        if pad == nil { link.buttonStyle(.plain) } else { link.buttonStyle(Pressable()) }
    }

    @ViewBuilder private var link: some View {
        switch item.page {
        case .movie(let movie): NavigationLink(value: movie) { cell }
        case .show(let show): NavigationLink(value: show) { cell }
        case .book(let book): NavigationLink(value: book) { cell }
        }
    }

    @ViewBuilder private var cell: some View {
        if pad == nil {
            PosterCell(picture: item.picture, title: item.title, subtitle: item.subtitle, symbol: item.symbol)
        } else {
            PadPoster(picture: item.picture, title: item.title, subtitle: item.subtitle, symbol: item.symbol)
        }
    }
}
