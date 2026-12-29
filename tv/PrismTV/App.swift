import SwiftUI

/// Prism on the Apple TV: the library from the server, played in Apple's own player. It connects as the iPhone does,
/// by asking the server and being allowed on a device already connected, and then talks to the same front door with
/// its own key. Built from the iPhone app's helper, store and player (ios/MediaManager), with screens of its own for the
/// remote.
@main
struct PrismTVApp: App {
    @State private var connection = Connection.shared
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            Group {
                if connection.pairing == nil {
                    ConnectFlow()
                } else {
                    TVTabs()
                }
            }
            .onChange(of: phase, initial: true) {
                if phase == .background { Player.shared.wentToBackground() }
                if phase == .active {
                    Task { await Reach.shared.check() }
                    if connection.pairing != nil {
                        Screens.shared.begin(unlessWithin: 600)     // Back after a while: every screen at once.
                        Task { await Preferences.shared.load() }
                    }
                }
            }
            .animation(.smooth, value: connection.pairing == nil)
        }
    }
}

/// Whether this TV is connected, and to which server Connect asks when it isn't. As the iPhone's Connection.
@Observable final class Connection {
    static let shared = Connection()

    nonisolated struct Last: Codable {
        let server: URL
        let name: String
    }

    private(set) var pairing = Helper.pairing
    /// The server Connect shows: typed, or the last one, as a preview's "connect:" names.
    var server = Preview.word("connect").flatMap(Connection.serverAddress) ?? Connection.last?.server
    /// Why this TV isn't connected any more, said quietly on Connect.
    var notice: String?

    nonisolated static var last: Last? {
        get { UserDefaults.standard.data(forKey: "lastServer").flatMap { try? JSONDecoder().decode(Last.self, from: $0) } }
        set { UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "lastServer") }
    }

    func name(of server: URL) -> String? { Self.last?.server == server ? Self.last?.name : nil }

    func paired(welcome: Bool = false) {
        pairing = Helper.pairing
        notice = nil
    }

    /// The person disconnected this TV, or it was removed on another device.
    func forget() {
        if let pairing {
            Self.last = Last(server: pairing.server, name: Helper.serverName)
            Helper.Pins.shared.forget(pairing.server, pin: pairing.pin)
        }
        server = pairing?.server ?? server
        VideoController.close()
        Helper.keep(nil)
        pairing = nil
        Remembered.forgetAll()
        // The next server may have no books, and none of this one's library, downloads, requests or answers.
        Store.shared.forgetServer()
        Screens.shared.forget()
        RequestStore.shared.forget()
        QuickRequests.shared.forget()
        BookAbouts.shared.forget()
        UserDefaults.standard.removeObject(forKey: "hasAudiobooks")
    }

    /// The server refused this TV's key: another device removed it (`by`, when the server knows).
    func removed(by: String? = nil) {
        guard pairing != nil else { return }
        notice = by.map { "\($0) removed this \(Helper.device)." } ?? "This \(Helper.device) was removed from \(Helper.serverName)."
        forget()
    }

    /// A typed address as the front door's: one on the home network ("192.168.1.20") as the server's door for TVs,
    /// https://192.168.1.20:4173, its certificate pinned (Helper.Pins); one on the tailnet with its port
    /// ("100.64.0.1:4172") as plain http, which WireGuard already encrypts; or "server.example.ts.net" as https. A
    /// preview names 127.0.0.1, either way.
    nonisolated static func serverAddress(_ text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespaces)
        guard var parts = URLComponents(string: text.contains("://") ? text : "//" + text), let host = parts.host?.lowercased()
        else { return nil }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false), octets = labels.compactMap { UInt8($0) }
        let isAddress = labels.count == 4 && octets.count == 4
        let isTailnet = isAddress && octets[0] == 100 && (64 ... 127).contains(octets[1]) && parts.port != nil
        let isHome = isAddress && (octets[0] == 10 || octets[0] == 172 && (16 ... 31).contains(octets[1])
                                   || octets[0] == 192 && octets[1] == 168)
        let scheme = host.hasSuffix(".ts.net") || isHome ? "https"
            : isTailnet ? "http"
            : host == "127.0.0.1" ? (parts.scheme == "https" ? "https" : "http")
            : nil
        guard let scheme, parts.scheme == nil || parts.scheme == scheme else { return nil }
        parts.scheme = scheme
        if isHome, parts.port == nil { parts.port = 4173 }
        return parts.url
    }
}

/// The TV's tabs, in the system's own sidebar, as Apple's TV app has them: eight are more than tvOS's tab bar shows at
/// once, and the sidebar folds into a small pill over the screen once a tab is chosen. Audiobooks shows once the server
/// has any, and from then on as the app opens. Only the tabs of the kinds of media the server is for show: on one for
/// books alone, Audiobooks, Downloads and Settings, opening on Audiobooks.
struct TVTabs: View {
    enum Section: String { case home, movies, shows, books, discover, downloads, search, settings }

    @State private var store = Store.shared
    @State private var section = Section(rawValue: Preview.word("tab") ?? "") ?? .home
    @AppStorage("hasAudiobooks") private var hasAudiobooks = false
    private let player = Player.shared

    init() {
        // Every screen's answers in one reply, asked for before the screens' own calls, which wait for it.
        Screens.shared.begin(unlessWithin: 600)
    }

    var body: some View {
        let parts = ServerParts.shared
        TabView(selection: $section) {
            if parts.offersVideo {
                Tab("Home", systemImage: "house", value: .home) { HomeScreen() }
            }
            if parts.offers("movies") {
                Tab("Movies", systemImage: "film", value: .movies) { LibraryGrid(kind: .movies) }
            }
            if parts.offers("shows") {
                Tab("TV Shows", systemImage: "tv", value: .shows) { LibraryGrid(kind: .shows) }
            }
            if hasAudiobooks || section == .books || !parts.offersVideo && parts.has("books") {
                Tab("Audiobooks", systemImage: "headphones", value: .books) { BooksScreen() }
            }
            if parts.offersVideo {
                Tab("Discover", systemImage: "sparkles", value: .discover) { DiscoverScreen() }
            }
            Tab("Downloads", systemImage: "arrow.down.circle", value: .downloads) { DownloadsScreen() }
            if parts.offersVideo {
                Tab(value: .search, role: .search) { SearchScreen() }
            }
            Tab("Settings", systemImage: "gearshape", value: .settings) { SettingsScreen() }
        }
        .tabViewStyle(.sidebarAdaptable)
        .environment(store)
        // A tab of a kind the server isn't for: Home, or on a server for books alone, Audiobooks.
        .onChange(of: [parts.offers("movies"), parts.offers("shows"), parts.has("books")], initial: true) {
            let isGone: Bool = switch section {
            case .home, .discover, .search: !parts.offersVideo
            case .movies, .shows: !parts.offers(section.rawValue)
            case .books, .downloads, .settings: false
            }
            if isGone { section = parts.offersVideo ? .home : parts.has("books") ? .books : .downloads }
        }
        .task { await store.refreshEverything() }
        .onChange(of: store.books?.books.contains { $0.audiobook != nil }) { _, has in
            if let has { hasAudiobooks = has }
        }
        // The book playing, over every tab: Menu leaves it while the book goes on, and its cover on Audiobooks brings
        // it back.
        .fullScreenCover(isPresented: Binding(get: { player.isShowingBook }, set: { player.isShowingBook = $0 })) {
            NowPlayingScreen()
        }
        // Play/Pause on the remote pauses the book anywhere in the app, as it does from Home with the book in the
        // background.
        .onPlayPauseCommand { if player.book != nil, player.playback != nil { player.togglePlay() } }
        .task {
            // Preferences come from the server, so Skip Intros and the rest are as on the other devices.
            await Preferences.shared.load()
        }
        .alert("Couldn’t Play", isPresented: Binding(get: { Player.shared.unstarted != nil }, set: { if !$0 { Player.shared.unstarted = nil } })) {
            Button("OK") {}
        } message: {
            Text(Player.shared.unstarted ?? "")
        }
        .alert(store.alert ?? "", isPresented: Binding(get: { store.alert != nil }, set: { if !$0 { store.alert = nil } })) {
            Button("OK") {}
        }
    }
}
