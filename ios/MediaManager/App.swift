import SwiftUI

@main
struct MediaManagerApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var connection = Connection.shared
    @Environment(\.scenePhase) private var phase
    @AppStorage("appearance") private var appearance = Appearance.automatic

    var body: some Scene {
        WindowGroup {
            Group {
                if connection.pairing == nil {
                    ConnectFlow()
                } else if connection.isWelcoming {
                    WelcomeScreen()
                } else {
                    AppTabs()
                }
            }
            .preferredColorScheme(appearance.scheme)
            .onOpenURL { connection.open($0) }
            .onChange(of: phase, initial: true) {
                if phase == .background {
                    Player.shared.wentToBackground()
                    Reader.shared.wentToBackground()
                    Notifier.shared.schedule()
                }
                if phase == .active {
                    Downloaded.shared.appeared()
                    Task { await Reach.shared.check() }
                    Task { await Reader.sendUnsent() }     // Places kept while the server didn't answer.
                    if connection.pairing != nil {
                        Screens.shared.begin(unlessWithin: 600)     // Back after a while: every screen at once.
                        Task { await Preferences.shared.load() }
                    }
                }
            }
            .task {
                // A preview pairs with the stand-in on its own: the system asks before a link opens the app.
                if connection.pairing == nil, let server = Preview.word("pair").flatMap(Connection.serverAddress) {
                    connection.link = (server, "AAAA-AAAA")
                }
            }
            .animation(Motion.layout, value: connection.pairing == nil)
            .animation(Motion.layout, value: connection.isWelcoming)
        }
        .commands {
            CommandGroup(replacing: .appSettings) { SettingsCommand() }
            CommandGroup(after: .toolbar) { ViewCommands() }
        }
    }
}

/// Settings…, ⌘, with a keyboard on the iPad.
private struct SettingsCommand: View {
    @FocusedValue(\.pad) private var pad

    var body: some View {
        Button("Settings…") { pad?.settings = [] }
            .keyboardShortcut(",")
            .disabled(pad == nil)
    }
}

/// Refresh, ⌘R, and the iPad's tabs, ⌘1 to ⌘6, in the View menu as on the Mac. Not under the offline screen.
private struct ViewCommands: View {
    @FocusedValue(\.pad) private var pad

    var body: some View {
        Group {
            Button("Refresh") { Task { await Store.shared.refreshEverything() } }.keyboardShortcut("r")
            Divider()
            ForEach(Array(PadTabs.Section.numbered.enumerated()), id: \.element) { index, section in
                Button(section.name) { pad?.section = section }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))))
            }
        }
        .disabled(pad == nil || !Reach.shared.isOnline)
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    /// Picks up a download iOS carried on while the app was closed.
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        _ = Downloaded.shared
        Notifier.shared.start()
        return true
    }

    /// iOS woke the app because a download finished while it was away.
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        Downloaded.shared.wake(completionHandler)
    }

    /// On iPhone the app stays upright, as the TV app does, but for the video player, which plays in landscape.
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        UIDevice.current.userInterfaceIdiom == .phone && !VideoController.isOnScreen ? .portrait : .all
    }
}

/// Whether this phone is connected, and to which server Connect asks when it isn't.
@Observable final class Connection {
    static let shared = Connection()

    /// The server this phone was last connected to, kept after it disconnects, so Connect can ask it again.
    nonisolated struct Last: Codable {
        let server: URL
        let name: String
    }

    private(set) var pairing = Helper.pairing
    /// From a pairing link: the Camera app opens one when it sees a Mac's code.
    var link: (server: URL, code: String)?
    /// The server Connect shows: one found nearby, typed, or the last one, as a preview's "connect:" names.
    var server = Preview.word("connect").flatMap(Connection.serverAddress) ?? Connection.last?.server
    /// Why this phone isn't connected any more, or wasn't let in, on a card on Connect.
    struct Notice: Equatable {
        let symbol, title, message: String
    }
    var notice: Notice?
    /// Welcome shows once, right after Connect.
    var isWelcoming = Preview.word("welcome") != nil

    /// Names servers said nearby, for Connect before they answer.
    var heard: [URL: String] = [:]

    nonisolated static var last: Last? {
        get { UserDefaults.standard.data(forKey: "lastServer").flatMap { try? JSONDecoder().decode(Last.self, from: $0) } }
        set { UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "lastServer") }
    }

    /// The name Connect uses for a server before it answers: as it said nearby, or the last one's. Nothing for an
    /// address typed or scanned: Connect then says its address.
    func name(of server: URL) -> String? {
        heard[server] ?? (Self.last?.server == server ? Self.last?.name : nil)
    }

    func paired(welcome: Bool = false) {
        pairing = Helper.pairing
        notice = nil
        guard welcome else { return }
        isWelcoming = true
        Reach.shared.answered()     // The server just did, or the tabs would wait for the next ping.
    }

    /// The person disconnected this phone, or it was removed on another device.
    func forget() {
        if let pairing {
            Self.last = Last(server: pairing.server, name: Helper.serverName)
            // At home, the next certificate the server shows is taken as it is then: it may have been set up again.
            Helper.Pins.shared.forget(pairing.server, pin: pairing.pin)
        }
        server = pairing?.server ?? server
        Helper.keep(nil)
        pairing = nil
        Remembered.forgetAll()
    }

    /// The server refused this phone's key: another device removed it (`by`, when the server knows).
    func removed(by: String? = nil) {
        guard pairing != nil else { return }
        notice = Notice(symbol: "minus.circle", title: "This \(Helper.device) was removed",
                        message: (by.map { "\($0) took it" } ?? "It was taken") + " off \(Helper.serverName). Choose Connect to ask again.")
        forget()
    }

    func open(_ url: URL) {
        if let found = Self.pairingLink(url.absoluteString) { link = found }
    }

    /// mediamanager://pair?server=…&public=…&code=…, as a Mac's Add iPhone shows it: the server's tailnet address, or
    /// its public address (frontdoor.py --public-port) where it has one and this device isn't on Tailscale.
    static func pairingLink(_ text: String) -> (server: URL, code: String)? {
        guard let parts = URLComponents(string: text), parts.scheme == "mediamanager", parts.host == "pair",
              let code = parts.queryItems?.first(where: { $0.name == "code" })?.value, !code.isEmpty else { return nil }
        let address = { (name: String) in parts.queryItems?.first(where: { $0.name == name })?.value.flatMap(serverAddress) }
        let tailnet = address("server"), outside = address("public")
        guard let server = tailnet.flatMap({ outside == nil || Tailscale.isOn(for: $0) ? $0 : nil }) ?? outside else { return nil }
        return (server, code)
    }

    /// "192.0.2.10:4172" as http://192.0.2.10:4172: the server's tailnet address, which needs no name lookup, in
    /// plain http that WireGuard already encrypts. Or "server.example.ts.net" as https://server.example.ts.net,
    /// which needs Tailscale's DNS. Or the server's public door, for a device without Tailscale, in https: its ts.net
    /// name on Funnel's port ("server.example.ts.net:8443"), or a name of the owner's. Or its door on the home network, at
    /// home without Tailscale: "192.168.1.20" as https://192.168.1.20:4173, its own certificate pinned (Helper.Pins).
    /// Nothing else: Tailscale's certificate is only for the ts.net name, and serve tells its sites apart by name, so the
    /// server's short name can't connect, nor can its home network's name (.local). A preview names 127.0.0.1, in http
    /// as the tailnet's stand-in, or https as the home network's.
    nonisolated static func serverAddress(_ text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespaces)
        guard var parts = URLComponents(string: text.contains("://") ? text : "//" + text), let host = parts.host?.lowercased(),
              ["", "/"].contains(parts.path), parts.query == nil, parts.fragment == nil, parts.user == nil else { return nil }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false), octets = labels.compactMap { UInt8($0) }
        // Four numbers and nothing else: not a name that starts with them, such as 100.64.0.1.example.com.
        let isTailnet = labels.count == 4 && octets.count == 4 && octets[0] == 100 && (64 ... 127).contains(octets[1]) && parts.port != nil
        // A private network's: 10/8, 172.16/12 or 192.168/16.
        let isHome = labels.count == 4 && octets.count == 4
            && (octets[0] == 10 || octets[0] == 172 && (16 ... 31).contains(octets[1]) || octets[0] == 192 && octets[1] == 168)
        // A name of two parts or more, none of them empty, that isn't an address or the home network's own (.local).
        let isName = labels.count > 1 && octets.count < labels.count && !labels.contains { $0.isEmpty }
            && !host.contains(":") && labels.last != "local"
        let scheme = isName || isHome || host == "127.0.0.1" && parts.scheme == "https" ? "https"
            : isTailnet || host == "127.0.0.1" ? "http" : nil
        guard let scheme, parts.scheme == nil || parts.scheme == scheme else { return nil }
        parts.scheme = scheme
        if isHome, parts.port == nil { parts.port = 4173 }     // The home network's door, as the installer opens it.
        parts.path = ""
        return parts.url
    }
}

/// The phone's tabs, or on an iPad wide enough for them the Mac's (PadTabs), with what both show over them. While the
/// server can’t be reached, one screen of what is on this phone covers them (OfflineScreen). They stay under it as they
/// were, so once the server answers the person is back on their page, at its place, with its search and its sheet.
struct AppTabs: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var store = Store.shared
    @State private var player = Player.shared
    @State private var downloads = Downloaded.shared
    /// The ebook opened offline: shown from here, over whichever screen, so the server answering doesn't close it.
    @State private var reading: Reader.Book?
    @State private var isOffline = !Reach.shared.isOnline
    /// The tabs are there: from launch, or opened while away, once the server first answers.
    @State private var hasTabs = Reach.shared.isOnline
    @State private var places = Places()
    /// For tests/phone-screens.py: "narrow:6" shows the iPad's window as narrow as a phone after 6 seconds, and "wide:6" as
    /// it was 6 seconds after that.
    @State private var isNarrowed = false

    init() {
        // Every screen's answers in one reply, asked for before the screens' own calls, which wait for it.
        Screens.shared.begin(unlessWithin: 600)
    }

    var body: some View {
        ZStack {
            if hasTabs {
                tabs
                    .opacity(isOffline ? 0 : 1)
                    .allowsHitTesting(!isOffline)
                    .accessibilityHidden(isOffline)
            }
            if isOffline { OfflineScreen(reading: $reading).accessibilityAddTraits(.isModal) }
        }
        .followsSystemMargin()
        .onChange(of: Reach.shared.isOnline) { _, isOnline in
            if isOnline {
                hasTabs = true
            } else {
                // The keyboard of a search under the offline screen, which keeps its words.
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }
            withAnimation(Motion.layout) { isOffline = !isOnline }
        }
        .environment(store)
        .modifier(AllowsRequests())
        .task { await Helper.refreshServer() }
        .alert("Couldn’t Do That", isPresented: Binding(get: { store.alert != nil }, set: { if !$0 { store.alert = nil } })) {
            Button("OK") {}
        } message: {
            Text(store.alert ?? "")
        }
        .alert("Download Stopped", isPresented: Binding(get: { downloads.failure != nil }, set: { if !$0 { downloads.failure = nil } })) {
            Button("OK") {}
        } message: {
            Text(downloads.failure ?? "")
        }
        .alert("Can’t Read Downloads", isPresented: Bindable(downloads).isSayingUnreadable) {
            Button("OK") {}
        } message: {
            Text(Downloaded.unreadable)
        }
        .alert("Couldn’t Play This", isPresented: Binding(get: { player.unstarted != nil }, set: { if !$0 { player.unstarted = nil } })) {
            Button("OK") {}
        } message: {
            Text(player.unstarted ?? "")
        }
        .sheet(isPresented: Binding(get: { player.isShowingBook }, set: { player.isShowingBook = $0 })) {
            NowPlayingScreen()
        }
        .fullScreenCover(item: $reading) { _ in ReaderScreen() }
        .onChange(of: reading) { if let reading { Task { await Reader.shared.open(reading) } } }
        .task { await Preview.play(store) }
        .task { await Preview.notice(store) }
        .task {
            for (word, narrows) in [("narrow", true), ("wide", false)] {
                guard let seconds = Preview.number(word) else { return }
                try? await Task.sleep(for: .seconds(seconds))
                isNarrowed = narrows
            }
        }
    }

    /// Each layout opens where the other was (`Places`).
    @ViewBuilder private var tabs: some View {
        // A phone is regular width too, held sideways while the player is up.
        let isWide = UIDevice.current.userInterfaceIdiom == .pad && sizeClass == .regular && !isNarrowed
        Group {
            if isWide { PadTabs(places: places) } else { MainTabs(places: places) }
        }
        .environment(\.places, places)
        .frame(maxWidth: isNarrowed ? 402 : .infinity)
    }
}

/// A device asking to connect, as the downloads poll found it: the Allow sheet, from the top-most screen that shows it,
/// the tabs or Settings over them, as a sheet presented from the tabs would close Settings.
struct AllowsRequests: ViewModifier {
    @State private var store = Store.shared
    @State private var allowing: JoinRequest?
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .sheet(item: $allowing, onDismiss: showNext) { request in
                AllowSheet(request: request) { allow in
                    allowing = nil
                    Task { await store.answer(request, allow: allow) }
                }
            }
            .onChange(of: store.joinRequest, initial: true) { showNext() }
            // Answered on another device, or it stopped asking.
            .onChange(of: store.joining) { if let allowing, !store.joining.contains(allowing) { self.allowing = nil } }
            // Settings closed over the tabs, which show what came meanwhile.
            .onChange(of: store.askers) { showNext() }
            .onAppear { store.askers.append(id) }
            .onDisappear { store.askers.removeAll { $0 == id } }
    }

    /// One request at a time. Dismissed, it is left for another device to answer.
    private func showNext() {
        guard allowing == nil, store.askers.last == id, let next = store.joinRequest else { return }
        store.showing(next)
        allowing = next
    }
}

/// The phone's tabs, as Apple's TV and Books apps lay theirs out: a sidebar on an iPad at compact width. Movies and TV
/// shows share Library, as a tab bar holds five.
struct MainTabs: View {
    enum Section: String { case home, library, books, downloads, requests }

    let places: Places
    @State private var section: Section
    @State private var player = Player.shared
    @Environment(Store.self) private var store
    @Environment(\.scenePhase) private var phase

    init(places: Places) {
        self.places = places
        _section = State(initialValue: places.isWide == true ? Self.carried(places.tab) : Self.opening())
    }

    var body: some View {
        TabView(selection: $section) {
            Tab("Home", systemImage: "house", value: Section.home) {
                HomeScreen(openDownloads: { section = .downloads }, openDiscover: { section = .requests },
                           openBooks: { section = .books })
            }
            if ServerParts.shared.offersVideo {
                Tab("Library", systemImage: "play.rectangle.on.rectangle", value: Section.library) { LibraryScreen() }
            }
            if ServerParts.shared.has("books") {
                Tab("Books", systemImage: "books.vertical", value: Section.books) { BooksScreen() }
            }
            Tab("Downloads", systemImage: "arrow.down.circle", value: Section.downloads) { DownloadsScreen() }
                .needsYou(store.problems)
            if ServerParts.shared.offersVideo {
                Tab("Discover", systemImage: "sparkle.magnifyingglass", value: Section.requests, role: .search) { RequestsScreen() }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory(isEnabled: player.book != nil) { MiniPlayer() }
        .onChange(of: section, initial: true) {
            places.tab = switch section {
            case .home: .home
            case .library: .movies     // Or the shows, as Library's own switch has it: the iPad's tabs ask it.
            case .books: .books
            case .downloads: .downloads
            case .requests: .requests
            }
        }
        // Books on show, and the server turns out to have none; or the library or Discover, and it's for books alone.
        .onChange(of: ServerParts.shared.has("books")) { _, has in
            if !has, section == .books { section = .home }
        }
        .onChange(of: ServerParts.shared.offersVideo) { _, offers in
            if !offers, [.library, .requests].contains(section) { section = .home }
        }
        // A tapped notification about a download, or about the server, whose settings are behind Home's gear.
        .onChange(of: store.following, initial: true) {
            switch store.following {
            case .download: section = .downloads
            case .server: section = .home
            default: break
            }
        }
        .task(id: phase) {
            // A device asking to connect shows on every tab. Home and Downloads read the downloads, which carry the
            // requests, every 5 seconds; the other tabs ask for the requests alone, less often, and not in the background.
            guard phase == .active else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                if section != .home, section != .downloads { await store.loadJoining() }
            }
        }
    }

    /// The phone's tab for the iPad's, which has the movies and the shows apart, and a tab of its own for the search.
    private static func carried(_ tab: PadTabs.Section) -> Section {
        switch tab {
        case .home: return .home
        case .movies, .shows:
            UserDefaults.standard.set(tab.rawValue, forKey: LibraryScreen.segment)
            return .library
        case .books: return .books
        case .downloads: return .downloads
        case .requests, .search: return .requests
        }
    }

    /// The tab "tab:" names; "tab:movies" and "tab:shows" open Library on that one, settled before Library opens.
    private static func opening() -> Section {
        guard let word = Preview.word("tab") else { return .home }
        if LibraryKind(rawValue: word) != nil {
            UserDefaults.standard.set(word, forKey: LibraryScreen.segment)
            return .library
        }
        return Section(rawValue: word) ?? .home
    }
}
