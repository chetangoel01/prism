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
            .animation(.smooth, value: connection.pairing == nil)
            .animation(.smooth, value: connection.isWelcoming)
        }
        .commands { CommandGroup(replacing: .appSettings) { SettingsCommand() } }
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
    /// Why this phone isn't connected any more, said quietly on Connect.
    var notice: String?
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
        if welcome { isWelcoming = true }
        notice = nil
    }

    /// The person disconnected this phone, or it was removed on another device.
    func forget() {
        if let pairing { Self.last = Last(server: pairing.server, name: Helper.serverName) }
        server = pairing?.server ?? server
        Helper.keep(nil)
        pairing = nil
    }

    /// The server refused this phone's key: another device removed it (`by`, when the server knows).
    func removed(by: String? = nil) {
        guard pairing != nil else { return }
        notice = by.map { "\($0) removed this \(Helper.device)." } ?? "This \(Helper.device) was removed from \(Helper.serverName)."
        forget()
    }

    func open(_ url: URL) {
        if let found = Self.pairingLink(url.absoluteString) { link = found }
    }

    /// mediamanager://pair?server=…&code=…, as a Mac's Add iPhone shows it.
    static func pairingLink(_ text: String) -> (server: URL, code: String)? {
        guard let parts = URLComponents(string: text), parts.scheme == "mediamanager", parts.host == "pair",
              let server = parts.queryItems?.first(where: { $0.name == "server" })?.value.flatMap(serverAddress),
              let code = parts.queryItems?.first(where: { $0.name == "code" })?.value, !code.isEmpty else { return nil }
        return (server, code)
    }

    /// "192.0.2.10:4172" as http://192.0.2.10:4172: the server's tailnet address, which needs no name lookup, in
    /// plain http that WireGuard already encrypts. Or "server.example.ts.net" as https://server.example.ts.net,
    /// which needs Tailscale's DNS. Nothing else: Tailscale's certificate is only for the ts.net name, and serve tells
    /// its sites apart by name, so the server's short name can't connect. A preview names 127.0.0.1.
    nonisolated static func serverAddress(_ text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespaces)
        guard var parts = URLComponents(string: text.contains("://") ? text : "//" + text), let host = parts.host?.lowercased()
        else { return nil }
        let octets = host.split(separator: ".").compactMap { UInt8($0) }
        let isTailnet = octets.count == 4 && octets[0] == 100 && (64 ... 127).contains(octets[1]) && parts.port != nil
        let scheme = host.hasSuffix(".ts.net") ? "https" : isTailnet || host == "127.0.0.1" ? "http" : nil
        guard let scheme, parts.scheme == nil || parts.scheme == scheme else { return nil }
        parts.scheme = scheme
        return parts.url
    }
}

/// The phone's tabs, or on an iPad wide enough for them the Mac's (PadTabs), with what both show over them.
struct AppTabs: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var store = Store.shared
    @State private var player = Player.shared
    @State private var downloads = Downloaded.shared

    init() {
        // Every screen's answers in one reply, asked for before the screens' own calls, which wait for it.
        Screens.shared.begin(unlessWithin: 600)
    }

    var body: some View {
        Group {
            // A phone is regular width too, held sideways while the player is up.
            if UIDevice.current.userInterfaceIdiom == .pad, sizeClass == .regular { PadTabs() } else { MainTabs() }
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
        .alert("Couldn’t Play This", isPresented: Binding(get: { player.unstarted != nil }, set: { if !$0 { player.unstarted = nil } })) {
            Button("OK") {}
        } message: {
            Text(player.unstarted ?? "")
        }
        .sheet(isPresented: Binding(get: { player.isShowingBook }, set: { player.isShowingBook = $0 })) {
            NowPlayingScreen()
        }
        .task { await Preview.play(store) }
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

    @State private var section = MainTabs.opening()
    @State private var player = Player.shared
    @Environment(Store.self) private var store
    @Environment(\.scenePhase) private var phase

    var body: some View {
        TabView(selection: $section) {
            Tab("Home", systemImage: "house", value: Section.home) { HomeScreen { section = .downloads } }
            Tab("Library", systemImage: "play.rectangle.on.rectangle", value: Section.library) { LibraryScreen() }
            if ServerParts.shared.has("books") {
                Tab("Books", systemImage: "books.vertical", value: Section.books) { BooksScreen() }
            }
            Tab("Downloads", systemImage: "arrow.down.circle", value: Section.downloads) { DownloadsScreen() }
            Tab("Discover", systemImage: "sparkle.magnifyingglass", value: Section.requests, role: .search) { RequestsScreen() }
        }
        .tabViewStyle(.sidebarAdaptable)
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory(isEnabled: player.book != nil) { MiniPlayer() }
        // Books on show, and the server turns out to have none.
        .onChange(of: ServerParts.shared.has("books")) { _, has in
            if !has, section == .books { section = .home }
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

    /// The tab "tab:" names; "tab:movies" and "tab:shows" open Library on that one, settled before Library opens.
    private static func opening() -> Section {
        guard let word = Preview.word("tab") else { return .home }
        if LibraryScreen.Kind(rawValue: word) != nil {
            UserDefaults.standard.set(word, forKey: LibraryScreen.segment)
            return .library
        }
        return Section(rawValue: word) ?? .home
    }
}
