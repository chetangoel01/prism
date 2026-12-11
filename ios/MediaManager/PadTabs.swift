import SwiftUI

/// The Mac's tabs on an iPad at regular width, in the system's floating tab bar that turns into a sidebar. Each tab's
/// toolbar has the server button at its trailing end. The phone and a narrow iPad keep MainTabs.
struct PadTabs: View {
    enum Section: String { case home, requests, movies, shows, books, downloads, search }

    @Environment(Store.self) private var store
    @State private var pad = Pad()
    @State private var player = Player.shared

    var body: some View {
        TabView(selection: $pad.section) {
            Tab("Home", systemImage: "house", value: Section.home) { PadHome() }
            Tab("Discover", systemImage: "sparkles", value: Section.requests) { PadDiscover() }
            Tab("Movies", systemImage: "film", value: Section.movies) { PadLibrary(kind: .movies) }
            Tab("TV Shows", systemImage: "tv", value: Section.shows) { PadLibrary(kind: .shows) }
            if ServerParts.shared.has("books") {
                Tab("Books", systemImage: "books.vertical", value: Section.books) { PadBooks() }
            }
            Tab("Downloads", systemImage: "arrow.down.circle", value: Section.downloads) { PadDownloads() }
                .badge(store.problems.count(where: \.badges))
            Tab(value: Section.search, role: .search) { PadSearch() }
        }
        .tabViewStyle(.sidebarAdaptable)
        .defaultAdaptableTabBarPlacement(.tabBar)
        // What scrolls under the bars softens there, on every page: the pages draw their own titles, which leaves the
        // system's choice with nothing to soften.
        .scrollEdgeEffectStyle(.soft, for: .top)
        .tabViewSearchActivation(.searchTabSelection)     // Choosing the search tab starts typing.
        .tabViewBottomAccessory(isEnabled: player.book != nil) { MiniPlayer() }
        // Books on show, and the server turns out to have none.
        .onChange(of: ServerParts.shared.has("books")) { _, has in
            if !has, pad.section == .books { pad.section = .home }
        }
        .environment(pad)
        .onGeometryChange(for: Bool.self) { $0.size.width < 1000 } action: { pad.isNarrow = $0 }
        .sheet(isPresented: Binding(get: { pad.settings != nil }, set: { if !$0 { pad.settings = nil } })) {
            SettingsScreen(opening: pad.settings)
                .tint(.primary)     // No blue, as on the iPad's pages.
                .presentationSizing(.page)
        }
        .focusedSceneValue(\.pad, pad)     // For Settings…, ⌘, with a keyboard.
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
    var section = Pad.opening()
    var settings: [SettingsPage]? = Preview.word("settings").map { SettingsPage(rawValue: $0)?.path ?? [] }
    var isNarrow = false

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

extension EnvironmentValues {
    /// Opens a Discover title on the stack of the iPad's tab on show, which each tab sets: its library page when it is
    /// in the library, else its page to ask for it.
    @Entry var openTitle: (SearchResults.Title) -> Void = { _ in }
    /// How far the bars reach down over a page's picture, which PadHeroPage puts up under them: so the picture knows
    /// how far it is pulled down.
    @Entry var barsOverPicture: CGFloat = 0
}

extension FocusedValues {
    /// The iPad's tabs, for the app's Settings… command.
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
                    if isOnShow {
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

/// A green dot and how fast the server downloads, "Idle", or "Offline" in red; just the dot when the window is narrow.
/// It opens what the Mac's capsule opens.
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
                        .foregroundStyle(store.server != .notAnswering || !Reach.shared.isOnline ? AnyShapeStyle(.primary) : AnyShapeStyle(.red))
                        .contentTransition(.numericText())
                }
            }
            .padding(.horizontal, pad.isNarrow ? 0 : 4)
            .animation(.smooth, value: words)
        }
        .accessibilityLabel(Helper.serverName)
        .accessibilityValue(words ?? "")
        .task {
            // "popover:1" opens it for tests/phone-screens.py, once the button has its place.
            guard Preview.word("popover") != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            isShowingPopover = true
        }
        .popover(isPresented: $isShowingPopover) {
            ServerPopover {
                wantsDetails = true
                isShowingPopover = false
            }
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
        // Offline is calm: what is on this iPad still plays.
        !Reach.shared.isOnline ? .secondary : store.server == .notAnswering ? .red : store.server == .dockerDown ? .orange
            : store.downloads == nil || store.downloadsError != nil ? .secondary : .green
    }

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
    let openDetails: () -> Void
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
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Text(Helper.serverName).font(.headline)
                let isOnline = store.server != .notAnswering
                Circle().fill(!Reach.shared.isOnline ? Color.secondary : isOnline ? .green : .red).frame(width: 7, height: 7)
                Text(isOnline ? "Online" : "Offline").font(.subheadline).foregroundStyle(.secondary)
            }
            if !Reach.shared.isOnline {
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
                        row("lock.shield", "VPN") { vpn }
                    }
                    row("internaldrive", "Drive") { Text("\(fileSize(list.freeSpace)) free").foregroundStyle(.secondary) }
                }
                .padding(.top, 10)
            }
            VStack(spacing: 0) {
                ForEach(store.problems.filter { $0.place == .server }) { problem in
                    row("exclamationmark.triangle", problem.name, tint: .orange) {
                        Text(problem.state).foregroundStyle(.orange)
                    }
                }
            }
            .padding(.top, store.downloadsError != nil && !store.problems.isEmpty ? 10 : 0)
            Divider().padding(.vertical, 10)
            Button(action: openDetails) {
                Text("Settings…").frame(maxWidth: .infinity, minHeight: 36, alignment: .leading).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .font(.callout)
        }
        .padding(20)
        .frame(width: 360)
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
        .animation(.smooth, value: list.downloadSpeed)
        .accessibilityElement(children: .combine)
    }

    private func row(_ symbol: String, _ title: String, tint: Color = .secondary, @ViewBuilder value: () -> some View) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(tint).frame(width: 22)
            Text(title)
            Spacer(minLength: 12)
            value()
        }
        .font(.callout)
        .lineLimit(1)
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
                Text(limit > 0 ? speed(limit) : "None")
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
            }
        }
        .tint(.secondary)
        .disabled(store.settings == nil || store.isChangingLimit)
    }

    @ViewBuilder private var vpn: some View {
        if let vpn = store.vpn {
            if !vpn.healthy {
                Text("Not connected").foregroundStyle(.orange)
            } else if !vpn.protected {
                Text("Needs checking").foregroundStyle(.orange)
            } else {
                Text(vpn.location.isEmpty ? vpn.country : vpn.location).foregroundStyle(.secondary)
            }
        } else {
            ProgressView().controlSize(.small)
        }
    }
}
