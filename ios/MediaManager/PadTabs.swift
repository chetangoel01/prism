import SwiftUI

/// The Mac's tabs on an iPad at regular width, in the system's floating tab bar that turns into a sidebar. Each tab's
/// toolbar has the server button at its trailing end. The phone and a narrow iPad keep MainTabs.
struct PadTabs: View {
    enum Section: String {
        case home, requests, movies, shows, books, downloads, search

        /// The Mac's six, in its order, which ⌘1 to ⌘6 follow: those of the kinds of media the server is for.
        static var numbered: [Section] {
            [.home, .requests, .movies, .shows, .books, .downloads].filter(\.isOffered)
        }

        /// Whether the server is for what this tab shows: Books only with Audiobookshelf, Movies and TV Shows each for
        /// its kind, and Discover and its search for either.
        var isOffered: Bool {
            let parts = ServerParts.shared
            switch self {
            case .books: return parts.has("books")
            case .movies: return parts.offers("movies")
            case .shows: return parts.offers("shows")
            case .requests, .search: return parts.offersVideo
            case .home, .downloads: return true
            }
        }

        var name: String {
            switch self {
            case .home: "Home"
            case .requests: "Discover"
            case .movies: "Movies"
            case .shows: "TV Shows"
            case .books: "Books"
            case .downloads: "Downloads"
            case .search: "Search"
            }
        }
    }

    let places: Places
    @Environment(Store.self) private var store
    @Environment(\.colorScheme) private var scheme
    @State private var pad: Pad
    @State private var player = Player.shared

    init(places: Places) {
        self.places = places
        _pad = State(initialValue: Pad(places))
    }

    var body: some View {
        TabView(selection: $pad.section) {
            Tab(Section.home.name, systemImage: "house", value: Section.home) { PadHome().isPageOfTab() }
            if Section.requests.isOffered {
                Tab(Section.requests.name, systemImage: "sparkles", value: Section.requests) { PadDiscover().isPageOfTab() }
            }
            if Section.movies.isOffered {
                Tab(Section.movies.name, systemImage: "film", value: Section.movies) { PadLibrary(kind: .movies).isPageOfTab() }
            }
            if Section.shows.isOffered {
                Tab(Section.shows.name, systemImage: "tv", value: Section.shows) { PadLibrary(kind: .shows).isPageOfTab() }
            }
            if ServerParts.shared.has("books") {
                Tab(Section.books.name, systemImage: "books.vertical", value: Section.books) { PadBooks().isPageOfTab() }
            }
            Tab(Section.downloads.name, systemImage: "arrow.down.circle", value: Section.downloads) { PadDownloads().isPageOfTab() }
                .needsYou(store.problems, counted: pad.showsSidebar)
            if Section.search.isOffered {
                Tab(value: Section.search, role: .search) { PadSearch().isPageOfTab() }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .defaultAdaptableTabBarPlacement(Preview.word("sidebar") == nil ? .tabBar : .sidebar)
        // What scrolls under the bars softens there, on every page: the pages draw their own titles, which leaves the
        // system's choice with nothing to soften.
        .scrollEdgeEffectStyle(.soft, for: .top)
        .tabViewSearchActivation(.searchTabSelection)     // Choosing the search tab starts typing.
        .tabViewBottomAccessory(isEnabled: player.book != nil) { MiniPlayer().tint(nil) }
        // The name of the tab on show: black, or white in dark, as on the Mac. Blue is hard to read on the bar's glass
        // over a page's picture. The sidebar fills its row with the colour instead, under a name that is always white: so
        // a grey in dark, on which that reads, and which reads on the sidebar itself, for the other tabs' symbols. The
        // pages keep the app's own colour (isPageOfTab).
        .tint(pad.showsSidebar && scheme == .dark ? Color(white: 0.46) : .primary)
        .onChange(of: pad.section, initial: true) { places.tab = pad.section }
        // A tab on show, and the server turns out not to be for what it shows: Books without Audiobookshelf, Movies or
        // TV Shows without its kind, Discover and its search without either.
        .onChange(of: [ServerParts.shared.has("books"), ServerParts.shared.offers("movies"), ServerParts.shared.offers("shows")]) {
            if !pad.section.isOffered { pad.section = .home }
        }
        // A tapped notification about a download, or about the server.
        .onChange(of: store.following, initial: true) {
            switch store.following {
            case .download: pad.section = .downloads
            case .server:
                store.followed()
                pad.settings = SettingsPage.server.path
            default: break
            }
        }
        .environment(pad)
        .onGeometryChange(for: Bool.self) { $0.size.width < 1000 } action: { pad.isNarrow = $0 }
        .sheet(isPresented: Binding(get: { pad.settings != nil }, set: { if !$0 { pad.settings = nil } })) {
            SettingsScreen(opening: pad.settings).presentationSizing(.page)
        }
        .focusedSceneValue(\.pad, pad)     // For the keyboard's shortcuts.
        .task { await store.refreshEverything() }
        .task {
            // Downloads move quickly, and the server button shows their speed on every tab, as a device asking to
            // connect shows; the stack less often.
            var turns = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                turns += 1
                await store.loadDownloads()
                if turns % 6 == 0 { await store.loadServices() }
            }
        }
    }
}

/// What the iPad's tabs share: the tab on show, whether Settings is open (on which page), and whether the window is too narrow
/// for the server button's speed.
@Observable final class Pad {
    var section: PadTabs.Section
    var settings: [SettingsPage]? = Preview.word("settings").map { SettingsPage(rawValue: $0)?.path ?? [] }
    var isNarrow = false
    /// The tabs are down the side, in iPadOS's sidebar, instead of across the top.
    var showsSidebar = false

    /// On the tab the phone's layout had on show, when this one takes over from it.
    init(_ places: Places) {
        section = places.isWide == false ? places.tab : Pad.opening()
        let isShows = UserDefaults.standard.string(forKey: LibraryScreen.segment) == LibraryKind.shows.rawValue
        if places.isWide == false, section == .movies, isShows { section = .shows }
    }

    /// The tab "tab:" names, for tests/phone-screens.py; the search tab for "search:", which searches Discover too,
    /// unless it is Books' search.
    private static func opening() -> PadTabs.Section {
        if Preview.word("search") != nil, Preview.word("tab") != "books" { return .search }
        return switch Preview.word("tab") {
        case "discover": .requests
        case let word?: PadTabs.Section(rawValue: word) ?? .home
        case nil: .home
        }
    }
}

private extension View {
    /// A tab's page, in the app's own colour. Only a page can see whether the tabs are in the sidebar, so it tells them.
    func isPageOfTab() -> some View { modifier(PageOfTab()) }
}

private struct PageOfTab: ViewModifier {
    @Environment(\.tabBarPlacement) private var placement
    @Environment(Pad.self) private var pad

    func body(content: Content) -> some View {
        content
            .tint(nil)
            .onChange(of: placement, initial: true) { if let placement { pad.showsSidebar = placement == .sidebar } }
    }
}

extension EnvironmentValues {
    /// How far the bars reach down over a page's picture, which PadHeroPage puts up under them: so the picture knows
    /// how far it is pulled down.
    @Entry var barsOverPicture: CGFloat = 0
}

extension FocusedValues {
    /// The iPad's tabs, for the app's commands: Settings… and the View menu's.
    @Entry var pad: Pad?
}

extension View {
    /// Back and Forward through a tab's stack from a keyboard, ⌘[ and ⌘], as on the Mac: going back keeps the pages it
    /// left for Forward, and a page opened anew forgets them. Only the tab on show answers.
    func pageHistory(_ path: Binding<NavigationPath>) -> some View { modifier(PageHistory(path: path)) }
}

private struct PageHistory: ViewModifier {
    @Binding var path: NavigationPath
    /// The stacks gone back from, the last one first for Forward.
    @State private var ahead: [NavigationPath] = []
    @State private var isGoingForward = false
    /// A tab not on show keeps its views, and its shortcuts would answer for the one on show.
    @State private var isOnShow = false

    func body(content: Content) -> some View {
        content
            .onChange(of: path) { old, new in
                if new.count < old.count { ahead.append(old) } else if new.count > old.count, !isGoingForward { ahead = [] }
                isGoingForward = false
            }
            .onAppear { isOnShow = true }
            .onDisappear { isOnShow = false }
            // The shortcuts only: the system's back button and edge swipe are what show.
            .background {
                Group {
                    if isOnShow, Reach.shared.isOnline {     // Not under the offline screen.
                        Button("Back") { path.removeLast() }.keyboardShortcut("[").disabled(path.isEmpty)
                        Button("Forward") {
                            guard let next = ahead.popLast() else { return }
                            isGoingForward = true
                            path = next
                        }
                        .keyboardShortcut("]").disabled(ahead.isEmpty)
                    }
                }
                .opacity(0)
                .accessibilityHidden(true)
            }
    }
}

extension View {
    /// The server button at the toolbar's trailing end, on the iPad's tabs and the pages they push. Nothing on the
    /// phone, so its screens can carry it too.
    func serverItem() -> some View { modifier(ServerItem()) }
}

private struct ServerItem: ViewModifier {
    @Environment(Pad.self) private var pad: Pad?

    func body(content: Content) -> some View {
        if let pad {
            content.toolbar {
                ToolbarItem(placement: .topBarTrailing) { ServerButton(pad: pad) }
            }
        } else {
            content
        }
    }
}

/// A dot and how fast the server downloads, "Idle", or "Offline" in red; just the dot when the window is narrow. The dot
/// is green, and orange while something needs attention. It opens what the Mac's capsule opens.
private struct ServerButton: View {
    let pad: Pad
    @Environment(Store.self) private var store
    @State private var isShowingPopover = false
    @State private var wantsDetails = false

    var body: some View {
        Button { isShowingPopover = true } label: {
            HStack(spacing: 7) {
                Circle().fill(tint).frame(width: 8, height: 8)
                if !pad.isNarrow, let words {
                    Text(words)
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(store.server != .notAnswering ? AnyShapeStyle(.primary) : AnyShapeStyle(.red))
                        .contentTransition(.numericText())
                }
            }
            .padding(.horizontal, pad.isNarrow ? 0 : 4)
            .animation(Motion.layout, value: words)
        }
        .accessibilityLabel(Helper.serverName)
        .accessibilityValue([words ?? "", needsYou ? "Needs attention" : ""].filter { !$0.isEmpty }.joined(separator: ", "))
        .task {
            // "popover:1" opens it for tests/phone-screens.py, once the button has its place.
            guard Preview.word("popover") != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            isShowingPopover = true
        }
        .popover(isPresented: $isShowingPopover) {
            ServerPopover(openDownloads: {
                isShowingPopover = false
                pad.section = .downloads
            }, openDetails: {
                wantsDetails = true
                isShowingPopover = false
            })
            // Settings opens once the popover has gone: a sheet asked for while it is still closing never shows.
            .onDisappear {
                if wantsDetails {
                    wantsDetails = false
                    pad.settings = []
                }
            }
        }
    }

    private var tint: Color {
        store.server == .notAnswering ? .red : store.server == .dockerDown || needsYou ? .orange
            : store.downloads == nil || store.downloadsError != nil ? .secondary : .green
    }

    /// Something on the server, or a download while the window is too narrow for the Downloads tab, whose own mark says it
    /// otherwise.
    private var needsYou: Bool { store.problems.contains { $0.place == .server || pad.isNarrow && $0.badges } }

    private var words: String? {
        if let status = store.server.status { return status }
        // An old speed would look current.
        guard let list = store.downloads, store.downloadsError == nil else { return nil }
        return list.downloadSpeed > 0 ? "↓ " + speed(list.downloadSpeed) : ServerParts.shared.resting
    }
}

/// As the Mac's: the speeds and the last ten minutes of them, the speed limit, where the VPN comes out, the free space,
/// and only what is wrong, then Settings.
private struct ServerPopover: View {
    let openDownloads, openDetails: () -> Void
    @Environment(Store.self) private var store

    private static let limits = [1, 2, 5, 10, 25].map { $0 * 1_000_000 }

    /// The last ten minutes of speeds. For "popover:1", photographed seconds after launch with a reading or two, ten
    /// minutes that wander up to the speed read now.
    private var samples: [(time: Date, speed: Int)] {
        guard Preview.word("popover") != nil, let now = store.history.last else { return store.history }
        let earlier = (0..<119).map { step in
            let t = Double(step)
            let share = 0.86 + 0.09 * sin(t / 6.5) + 0.05 * sin(t / 1.9) - 0.4 * max(0, 1 - t / 14)
            return (time: now.time.addingTimeInterval(-5 * Double(119 - step)), speed: Int(Double(now.speed) * share))
        }
        return earlier + [now]
    }

    var body: some View {
        let isAway = !Reach.shared.isOnline     // It went away with this open.
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Text(Helper.serverName).font(.headline)
                // Out of reach is calm: what is on this iPad still plays.
                Circle().fill(isAway ? Color.secondary : store.server != .notAnswering ? .green : .red).frame(width: 7, height: 7)
                Text(isAway || store.server == .notAnswering ? "Offline" : "Online").font(.subheadline).foregroundStyle(.secondary)
            }
            if isAway {
                if let since = Reach.shared.since {
                    Text(lastAnswered(since)).font(.subheadline).foregroundStyle(.secondary).padding(.top, 8)
                }
            } else if store.downloadsError != nil {
                // Only when it says more than the header and the rows below do.
                if store.server != .dockerDown, let detail = ServerState.detail(store.downloadsError) {
                    Text(detail).font(.subheadline).foregroundStyle(.secondary).padding(.top, 8)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if let list = store.downloads {
                // qBittorrent runs only behind the VPN: without one, nothing downloads.
                let downloads = ServerParts.shared.has("vpn")
                if downloads { speeds(list).padding(.top, 10) }
                // Nothing to draw for ten minutes of nothing.
                if downloads, samples.contains(where: { $0.speed > 0 }) {
                    SpeedGraph(samples: samples).frame(height: 50).padding(.top, 14)
                }
                VStack(spacing: 0) {
                    if downloads {
                        row("gauge.with.needle", "Speed limit") { limitMenu }
                        row(vpnTrouble == nil ? "lock.shield" : "exclamationmark.shield", "VPN",
                            tint: vpnTrouble == nil ? .secondary : .orange) { vpn }
                    }
                    row("internaldrive", "Drive") { Text("\(fileSize(list.freeSpace)) free").foregroundStyle(.secondary) }
                }
                .padding(.top, 10)
            }
            let problems = isAway ? [] : store.problems.filter { $0.place == .server }
            VStack(spacing: 0) {
                ForEach(problems) { problem in
                    // In the ordinary colour: orange words are lost on the popover's glass over a page's picture.
                    row("exclamationmark.triangle", problem.name, tint: .orange) { Text(problem.state).fontWeight(.semibold) }
                }
                let downloads = isAway ? 0 : store.problems.count { $0.place != .server && $0.badges }
                if downloads > 0 {
                    Button(action: openDownloads) {
                        row("exclamationmark.triangle", "Downloads", tint: .orange) {
                            Text(downloads == 1 ? "1 needs attention" : "\(downloads) need attention").fontWeight(.semibold)
                            Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, store.downloadsError != nil && !problems.isEmpty ? 10 : 0)
            Divider().padding(.vertical, 10)
            Button(action: openDetails) {
                Text("Settings…").frame(maxWidth: .infinity, minHeight: 36, alignment: .leading).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .font(.callout)
        }
        .padding(20)
        .frame(width: 360)
        .keepsToItsRoom()
        .task {
            async let vpn: Void = store.loadVPN()
            async let services: Void = store.loadServices()
            async let settings: Void = store.loadSettings()
            _ = await (vpn, services, settings)
        }
    }

    /// "↓ 15.3 MB/s" large, with the upload speed small beside it.
    private func speeds(_ list: DownloadList) -> some View {
        let parts = fileSize(list.downloadSpeed).split(separator: " ")
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            if list.downloadSpeed > 0, parts.count == 2 {
                Image(systemName: "arrow.down").font(.title2.weight(.semibold))
                Text(String(parts[0])).font(.largeTitle.weight(.semibold))
                Text(parts[1] + "/s").font(.headline).foregroundStyle(.secondary)
            } else {
                Text(ServerParts.shared.resting).font(.largeTitle.weight(.semibold))
            }
            if list.uploadSpeed > 0 {
                Text("↑ " + speed(list.uploadSpeed)).font(.subheadline).foregroundStyle(.secondary).padding(.leading, 6)
            }
        }
        .monospacedDigit()
        .contentTransition(.numericText())
        .animation(Motion.layout, value: list.downloadSpeed)
        .accessibilityElement(children: .combine)
    }

    private func row(_ symbol: String, _ title: String, tint: Color = .secondary, @ViewBuilder value: () -> some View) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).keepsToItsRoom().foregroundStyle(tint).frame(width: 22)
            Text(title)
            Spacer(minLength: 12)
            value()
        }
        .font(.callout)
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .frame(height: 44)
    }

    private var limitMenu: some View {
        let limit = store.settings?.downloadLimit ?? 0
        return Menu {
            Picker("Speed Limit", selection: Binding(get: { limit }, set: { new in Task { await store.setDownloadLimit(new) } })) {
                Text("Unlimited").tag(0)
                ForEach(Set(Self.limits + [limit]).subtracting([0]).sorted(), id: \.self) { Text(speed($0)).tag($0) }
            }
        } label: {
            HStack(spacing: 4) {
                Text(limit > 0 ? speed(limit) : "Unlimited")
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
            }
        }
        .tint(.secondary)
        .disabled(store.settings == nil || store.isChangingLimit)
    }

    private var vpnTrouble: String? { store.vpnIsUnknown ? nil : store.vpn?.trouble }

    @ViewBuilder private var vpn: some View {
        if store.vpnIsUnknown {
            Text("Unknown").foregroundStyle(.secondary)
        } else if let vpnTrouble {
            Text(vpnTrouble).fontWeight(.semibold)
        } else if let vpn = store.vpn {
            Text(vpn.place).foregroundStyle(.secondary)
        } else {
            ProgressView().controlSize(.small)
        }
    }
}
