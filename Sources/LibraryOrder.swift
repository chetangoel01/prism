import SwiftUI

/// The library's two pages of posters.
enum LibraryKind: String {
    case movies, shows
    var title: String { self == .movies ? "Movies" : "TV Shows" }
    var symbol: String { self == .movies ? "film" : "tv" }
    var product: String { self == .movies ? "Radarr" : "Sonarr" }
    /// As the helper's `errors` names it.
    var source: String { self == .movies ? "radarr" : "sonarr" }
}

/// The order of one page's posters and which of them show, as the person left them on this device.
@Observable final class LibraryOrder {
    enum Sort: String, CaseIterable {
        case added = "Recently Added", title = "Title", year = "Year", size = "Size"
    }

    /// Which titles show. A show has no place kept for it, so the shows' filter is by genre alone.
    enum Filter: Hashable {
        case all, unwatched, inProgress, fourK, onThisDevice, genre(String)

        /// As it is kept: "unwatched", or a genre by its name, "genre:Drama".
        var word: String {
            if case .genre(let genre) = self { "genre:" + genre } else { "\(self)" }
        }

        init?(word: String) {
            if word.hasPrefix("genre:") {
                self = .genre(String(word.dropFirst(6)))
            } else if let plain = [Filter.all, .unwatched, .inProgress, .fourK, .onThisDevice].first(where: { $0.word == word }) {
                self = plain
            } else {
                return nil
            }
        }

        func name(_ kind: LibraryKind) -> String {
            switch self {
            case .all: kind == .movies ? "All Movies" : "All Shows"
            case .unwatched: "Unwatched"
            case .inProgress: "In Progress"
            case .fourK: "4K"
            case .onThisDevice: "On This \(Helper.device)"
            case .genre(let genre): genre
            }
        }

        /// The empty page's title when nothing matches: "No Unwatched Movies", "Nothing on This Mac", and with a search
        /// too, "No Unwatched Movies Match “dune”".
        func nothing(_ kind: LibraryKind, matching search: String = "") -> String {
            let titles = kind == .movies ? "Movies" : "Shows"
            let nothing = switch self {
            case .all: "No \(titles)"
            case .unwatched: "No Unwatched \(titles)"
            case .inProgress: "No \(titles) in Progress"
            case .fourK: "No 4K \(titles)"
            case .onThisDevice: "Nothing on This \(Helper.device)"
            case .genre(let genre): "No \(genre) \(titles)"
            }
            return search.isEmpty ? nothing : "\(nothing) \(self == .onThisDevice ? "Matches" : "Match") “\(search)”"
        }
    }

    private static let movies = LibraryOrder(.movies)
    private static let shows = LibraryOrder(.shows)
    static func of(_ kind: LibraryKind) -> LibraryOrder { kind == .movies ? movies : shows }

    var sort: Sort { didSet { keep(sort.rawValue, as: "sort") } }
    var filter: Filter { didSet { keep(filter.word, as: "filter") } }
    @ObservationIgnored private let kind: LibraryKind

    /// The picture tests' "sort:title", and "filter:inProgress" or "filter:Drama", which this device doesn't keep.
    private init(_ kind: LibraryKind) {
        self.kind = kind
        let kept = { UserDefaults.standard.string(forKey: Self.key($0, kind)) }
        sort = if let word = Preview.word("sort") { Sort.allCases.first { "\($0)" == word } ?? .added }
            else { kept("sort").flatMap(Sort.init(rawValue:)) ?? .added }
        filter = if let word = Preview.word("filter") { Filter(word: word) ?? .genre(word) }
            else { kept("filter").flatMap(Filter.init(word:)) ?? .all }
    }

    private static func key(_ name: String, _ kind: LibraryKind) -> String { "library.\(kind.rawValue).\(name)" }

    private func keep(_ value: String, as name: String) {
        if !Preview.isOn { UserDefaults.standard.set(value, forKey: Self.key(name, kind)) }
    }

    /// A genre no title has any more is no filter. None at all are the library's not having come yet.
    func drop(unless genres: [String]) {
        if case .genre(let genre) = filter, !genres.isEmpty, !genres.contains(genre) { filter = .all }
    }
}

extension Library.Movie {
    /// The filters it shows under.
    @MainActor var filters: Set<LibraryOrder.Filter> {
        let at = viewing.flatMap { resumePoint($0) }
        var filters: Set<LibraryOrder.Filter> = [.all]
        if viewing?.played != true, at == nil { filters.insert(.unwatched) }
        if at != nil { filters.insert(.inProgress) }
        if label == "4K" { filters.insert(.fourK) }
        if Downloaded.shared.state(of: .movie(tmdbId)) == .kept { filters.insert(.onThisDevice) }
        return filters.union(genres.map(LibraryOrder.Filter.genre))
    }
}

extension Library.Show {
    @MainActor var filters: Set<LibraryOrder.Filter> { Set([LibraryOrder.Filter.all] + genres.map(LibraryOrder.Filter.genre)) }
}

extension Library {
    /// The genres in use on one of its pages, by name.
    func genres(_ kind: LibraryKind) -> [String] {
        let all = kind == .movies ? (movies ?? []).flatMap(\.genres) : (shows ?? []).flatMap(\.genres)
        return Set(all).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}

/// The filter's menu: what a movie can be, then the genres in use.
struct LibraryFilterPicker: View {
    let kind: LibraryKind
    let genres: [String]
    @Bindable var order: LibraryOrder

    var body: some View {
        Picker(kind.title, selection: $order.filter) {
            Text(LibraryOrder.Filter.all.name(kind)).tag(LibraryOrder.Filter.all)
            if kind == .movies {
                ForEach([LibraryOrder.Filter.unwatched, .inProgress, .fourK, .onThisDevice], id: \.self) { Text($0.name(kind)).tag($0) }
            }
        }
        .pickerStyle(.inline)
        Picker("Genre", selection: $order.filter) {
            ForEach(genres, id: \.self) { Text($0).tag(LibraryOrder.Filter.genre($0)) }
        }
        .pickerStyle(.inline)
    }
}

/// The order's menu.
struct LibrarySortPicker: View {
    @Bindable var order: LibraryOrder

    var body: some View {
        Picker("Sort By", selection: $order.sort) {
            ForEach(LibraryOrder.Sort.allCases, id: \.self) { Text($0.rawValue) }
        }
        .pickerStyle(.inline)
    }
}
