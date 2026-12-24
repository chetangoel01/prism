import SwiftUI

/// Every movie, or every show, as a wall of posters in title order.
struct LibraryGrid: View {
    enum Kind { case movies, shows }

    let kind: Kind
    @Environment(Store.self) private var store

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(TVLook.poster), spacing: TVLook.gap), count: 6),
                          alignment: .leading, spacing: 60) {
                    switch kind {
                    case .movies:
                        ForEach(sorted(store.library?.movies ?? [], by: \.title)) { movie in
                            NavigationLink(value: movie) {
                                PosterCard(picture: movie.picture, title: movie.title, subtitle: movie.year > 0 ? String(movie.year) : "")
                            }
                            .buttonStyle(.borderless)
                        }
                    case .shows:
                        ForEach(sorted(store.library?.shows ?? [], by: \.title)) { show in
                            NavigationLink(value: show) {
                                PosterCard(picture: show.picture, title: show.title, subtitle: seasonCount(show), symbol: "tv")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
                .padding(.horizontal, TVLook.margin)
                .padding(.vertical, 40)
            }
            .overlay {
                if store.library == nil {
                    if let failure = store.libraryFailure {
                        ContentUnavailableView("Couldn’t Load Your Library", systemImage: "exclamationmark.triangle", description: Text(failure))
                    } else {
                        ProgressView()
                    }
                } else if isEmpty {
                    ContentUnavailableView(kind == .movies ? "No Movies Yet" : "No Shows Yet", systemImage: kind == .movies ? "film" : "tv",
                                           description: Text("What you request in Prism on your iPhone or Mac shows here once it downloads."))
                }
            }
            .libraryDestinations()
        }
    }

    private var isEmpty: Bool { kind == .movies ? store.library?.movies?.isEmpty != false : store.library?.shows?.isEmpty != false }
}

/// By title as a person reads a shelf: "The Batman" under B.
func sorted<Item>(_ items: [Item], by title: KeyPath<Item, String>) -> [Item] {
    items.sorted { sortKey($0[keyPath: title]).localizedStandardCompare(sortKey($1[keyPath: title])) == .orderedAscending }
}

private func sortKey(_ title: String) -> String {
    for article in ["The ", "A ", "An "] where title.hasPrefix(article) { return String(title.dropFirst(article.count)) }
    return title
}

/// The library searched by title, with the system's own search field and keyboard.
struct SearchScreen: View {
    @Environment(Store.self) private var store
    @State private var text = Preview.word("search")?.replacing("_", with: " ") ?? ""

    private var movies: [Library.Movie] {
        let words = text.trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty else { return [] }
        return sorted((store.library?.movies ?? []).filter { $0.title.localizedStandardContains(words) }, by: \.title)
    }

    private var shows: [Library.Show] {
        let words = text.trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty else { return [] }
        return sorted((store.library?.shows ?? []).filter { $0.title.localizedStandardContains(words) }, by: \.title)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 40) {
                    if !movies.isEmpty {
                        Shelf(title: "Movies") {
                            ForEach(movies) { movie in
                                NavigationLink(value: movie) {
                                    PosterCard(picture: movie.picture, title: movie.title, subtitle: movie.year > 0 ? String(movie.year) : "")
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                    if !shows.isEmpty {
                        Shelf(title: "TV Shows") {
                            ForEach(shows) { show in
                                NavigationLink(value: show) {
                                    PosterCard(picture: show.picture, title: show.title, subtitle: seasonCount(show), symbol: "tv")
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                }
            }
            .overlay {
                if !text.trimmingCharacters(in: .whitespaces).isEmpty, movies.isEmpty, shows.isEmpty {
                    ContentUnavailableView.search(text: text)
                }
            }
            .searchable(text: $text, prompt: "Movies and Shows in Your Library")
            .libraryDestinations()
        }
    }
}
