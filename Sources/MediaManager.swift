import SwiftUI

@main
enum Main {
    static func main() async {
        signal(SIGPIPE, SIG_IGN)     // ssh can exit before it reads the request.
        if CommandLine.arguments.contains("--call") {
            await Check.call()
        } else if CommandLine.arguments.contains("--read") {
            await Check.read()
        } else if CommandLine.arguments.contains("--pictures") {
            await Check.pictures()
        } else {
            MediaManagerApp.main()
        }
    }
}

struct MediaManagerApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var store = Store()
    @AppStorage("showsMenuBarItem") private var showsMenuBarItem = true
    @State private var setup = Setup.shared

    init() {
        // Every screen's answers in one reply, asked for before the screens' own calls, which wait for it.
        Screens.shared.begin()
    }

    // Reads nothing that changes with the screen on show: when this runs again, the menu bar item is drawn again.
    // Setup's isGoing changes only as a run starts and ends.
    var body: some Scene {
        Window("Prism", id: "main") {
            ContentView().environment(store)
        }
        .defaultSize(width: 1280, height: 800)
        .commands {
            CommandGroup(after: .toolbar) {
                Button("Refresh") { Task { await store.refreshEverything() } }.keyboardShortcut("r")
                Divider()
                ForEach(Array(store.sections.enumerated()), id: \.element) { index, item in
                    Button(item.rawValue) { store.show(item) }
                        .keyboardShortcut(KeyEquivalent(Character(String(index + 1))))
                }
                Divider()
            }
            FindCommand()
            TextSizeCommands(store: store)
            SetupCommand()
            // macOS's own About window, with the privacy policy, support and the credits (AboutPanel); the Help menu
            // opens the first two.
            CommandGroup(replacing: .appInfo) {
                Button("About Prism") { AboutPanel.show() }
            }
            CommandGroup(replacing: .help) {
                Link("Prism Support", destination: About.support)
                Link("Privacy Policy", destination: About.privacyPolicy)
            }
        }

        SwiftUI.Settings {
            SettingsView().environment(store)
        }

        Window("Server Details", id: "server") {
            ServerDetails().environment(store)
        }
        .defaultSize(width: 540, height: 720)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.suppressed)

        Window("Player", id: "player") {
            PlayerWindow()
        }
        .defaultSize(width: 1280, height: 760)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.suppressed)
        .commandsRemoved()     // Opened by a Play button, never empty from the Window menu.

        Window("Reader", id: "reader") {
            ReaderWindow()
        }
        .defaultSize(width: 860, height: 900)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.suppressed)
        .commandsRemoved()     // Opened by a Read button.

        Window("Prism Setup", id: "setup") {
            SetupWindow().environment(store)
        }
        .defaultSize(width: 760, height: 720)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.suppressed)
        .commandsRemoved()     // Opened from Connect, or the menu bar while setup goes on.

        // On show while setup goes on, even when the person turned it off.
        MenuBarExtra(isInserted: Binding(get: { showsMenuBarItem || setup.isGoing }, set: { showsMenuBarItem = $0 })) {
            MenuBarMenu().environment(store)
        } label: {
            MenuBarLabel().modifier(Preview.Lifecycle()).environment(store)
        }
        .menuBarExtraStyle(.menu)
    }
}

/// Prism Setup in the Window menu on a Mac setup made the server, for its last page: the pairing code, and Choose VPN
/// File… when downloads are off.
private struct SetupCommand: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(before: .windowList) {
            if Connection.shared.isLocal && Setup.shared.mode != nil {
                Button("Prism Setup") { openWindow(id: "setup") }
                Divider()
            }
        }
    }
}

/// Its own commands, so the search button that comes and goes with each screen changes only this menu item.
private struct FindCommand: Commands {
    @FocusedValue(\.find) private var find

    var body: some Commands {
        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Find") { find?() }.keyboardShortcut("f").disabled(find == nil)
        }
    }
}

/// The reader's text size and chapters in the View menu while the reader is in front, as Apple's Books has them.
/// Otherwise ⌘[ and ⌘] are Back and Forward through the main window's pages, as in Safari and Finder.
private struct TextSizeCommands: Commands {
    @FocusedValue(\.reader) private var reader
    let store: Store
    @FocusedValue(\.pushed) private var pushed
    @FocusedValue(\.ahead) private var ahead

    var body: some Commands {
        CommandGroup(after: .toolbar) {
            if reader == true {
                Button("Make Text Bigger") { Reader.shared.resize(by: 0.1) }.keyboardShortcut("=")
                Button("Make Text Smaller") { Reader.shared.resize(by: -0.1) }.keyboardShortcut("-")
                Divider()
                // At once, as every turn from the keyboard is: a key pressed again and again never waits for a slide.
                Button("Previous Chapter") { Reader.shared.turn(by: -1, animated: false) }.keyboardShortcut("[")
                Button("Next Chapter") { Reader.shared.turn(by: 1, animated: false) }.keyboardShortcut("]")
                Divider()
            } else {
                Button("Back") { store.goBack() }.keyboardShortcut("[").disabled(pushed != true)
                Button("Forward") { store.goForward() }.keyboardShortcut("]").disabled(ahead != true)
                Divider()
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// With the menu bar item on show, the app lives there once its window is closed.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !Store.showsMenuBarItem && !Setup.shared.isGoing
    }

    /// Prism in the Dock while setup goes on, or didn't finish, shows setup.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard Setup.shared.isUnfinished, let show = Setup.shared.show else { return true }
        show()
        return false
    }

    /// The preferences as another device may have changed them, and downloads watched long enough ago.
    func applicationDidBecomeActive(_ notification: Notification) {
        Downloaded.shared.sweep()
        Task { await Preferences.shared.load() }
    }

    /// Tells the server where the person stopped before quitting, waiting a few seconds at most.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard Player.shared.hasSession else { return .terminateNow }
        Task {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await Player.shared.stop() }
                group.addTask { try? await Task.sleep(for: .seconds(4)) }
                await group.next()
                group.cancelAll()
            }
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Notifier.shared.start()
        Appearance.apply()
        Downloaded.shared.sweep()
        Task { await Preferences.shared.load() }
        Task { await Downloaded.shared.sendPlaces() }     // Watched in a download while the server was away.
        Task { await Setup.shared.attach() }     // A setup run that went on while the app was closed.
        Task { await Connection.shared.pairOverSSH() }     // Calls over HTTP from then on, where ssh took 0.7 s each.
        let event = NSAppleEventManager.shared().currentAppleEvent
        let atLogin = event?.eventID == kAEOpenApplication
            && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        guard Store.showsMenuBarItem, atLogin || Preview.word("login") != nil else { return }
        // Opened at login: it starts in the menu bar, without its window. The window exists only after this returns.
        DispatchQueue.main.async {
            for window in NSApp.windows where window.canBecomeMain { window.close() }
            Dock.update()     // Nothing in the window had appeared, to say so as it closes: its icon stayed in the Dock.
        }
    }
}

/// In the Dock while a window is open; only in the menu bar once all are closed, when the menu bar item is on show.
enum Dock {
    static func update() {
        // After the window that closed is gone.
        DispatchQueue.main.async {
            let isOpen = NSApp.windows.contains { $0.isVisible && $0.canBecomeMain }
            let showsDock = isOpen || !Store.showsMenuBarItem && !Setup.shared.isGoing
            NSApp.setActivationPolicy(showsDock ? .regular : .accessory)
        }
    }
}

/// Back and Forward in the main window from the mouse's side buttons and the trackpad, as Safari and Finder have them.
/// A swipe follows the system's "Swipe between pages", and starts only where nothing under the pointer can still
/// scroll that way, so a row of posters scrolls to its end before the page turns.
enum PageGestures {
    private static var monitor: Any?
    /// A trackpad scroll has just begun in the main window, and its first move says whether it is a swipe.
    private static var isDeciding = false

    static func start(_ store: Store) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.otherMouseDown, .scrollWheel, .swipe]) { event in
            guard let window = event.window, window.identifier?.rawValue.hasPrefix("main") == true,
                  window.attachedSheet == nil else { return event }
            switch event.type {
            case .otherMouseDown where event.buttonNumber == 3: store.goBack()
            case .otherMouseDown where event.buttonNumber == 4: store.goForward()
            case .swipe where event.deltaX != 0:     // Three fingers, where the setting says so.
                event.deltaX > 0 ? store.goBack() : store.goForward()
            case .scrollWheel where swipes(event, in: window, store): break
            default: return event
            }
            return nil
        }
    }

    /// Tracks the scroll as the system's page swipe, if it is one: sideways, from a page with somewhere to go that way.
    private static func swipes(_ event: NSEvent, in window: NSWindow, _ store: Store) -> Bool {
        if event.phase == .began { isDeciding = NSEvent.isSwipeTrackingFromScrollEventsEnabled }
        guard isDeciding, event.phase == .changed, event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 else { return false }
        isDeciding = false
        let back = event.scrollingDeltaX > 0     // Fingers to the right, as Safari goes back.
        guard abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY), back ? store.canGoBack : store.canGoForward,
              !canScroll(at: event.locationInWindow, in: window, back: back) else { return false }
        var isDone = false
        event.trackSwipeEvent(options: [.lockDirection, .clampGestureAmount], dampenAmountThresholdMin: back ? 0 : -1,
                              max: back ? 1 : 0) { _, phase, _, _ in
            guard phase == .ended, !isDone else { return }
            isDone = true
            back ? store.goBack() : store.goForward()
        }
        return true
    }

    /// Whether a view under the point can still scroll that way, as a row of posters short of its end.
    private static func canScroll(at point: NSPoint, in window: NSWindow, back: Bool) -> Bool {
        guard let content = window.contentView, let frame = content.superview else { return false }
        var view = content.hitTest(frame.convert(point, from: nil))
        while let found = view {
            if let scroll = found as? NSScrollView, let document = scroll.documentView {
                let shown = scroll.contentView.bounds, x = shown.minX - document.frame.minX
                let room = document.frame.width - shown.width
                if room > 1, back ? x > 0.5 : x < room - 0.5 { return true }
            }
            view = found.superview
        }
        return false
    }
}

extension FocusedValues {
    /// Opens the search field and puts the keyboard in it, while the screen on show has one.
    @Entry var find: (() -> Void)?
    /// True in the reader window.
    @Entry var reader: Bool?
    /// True in the main window while a page is pushed over its screen.
    @Entry var pushed: Bool?
    /// True in the main window while Forward has pages to go to.
    @Entry var ahead: Bool?
}

extension View {
    /// Gives the screen the toolbar's search while it is on show. `submit` runs on Return.
    func findable(_ text: Binding<String>, prompt: String, submit: @escaping () -> Void = {}) -> some View {
        modifier(Findable(text: text, prompt: prompt, submit: submit))
    }
}

/// What the screen on show wants in the toolbar's search field.
struct Find: Equatable {
    let id: UUID
    let text: Binding<String>
    let prompt: String
    let submit: () -> Void

    static func == (a: Find, b: Find) -> Bool { a.id == b.id }

    struct Key: PreferenceKey {
        static let defaultValue: Find? = nil
        static func reduce(value: inout Find?, nextValue: () -> Find?) { value = value ?? nextValue() }
    }
}

private struct Findable: ViewModifier {
    @Binding var text: String
    let prompt: String
    let submit: () -> Void
    @State private var id = UUID()
    @Environment(\.isOnShow) private var isOnShow

    func body(content: Content) -> some View {
        content.preference(key: Find.Key.self, value: isOnShow ? Find(id: id, text: $text, prompt: prompt, submit: submit) : nil)
    }
}

/// Stacks the kept screens. The one on show fills the space. The others stay the size they last had, so they are
/// not laid out again on every frame while the window is resized.
private struct ScreenStack: Layout {
    struct Screen: LayoutValueKey {
        static let defaultValue: (ContentView.Section, isOnShow: Bool) = (.home, true)
    }

    func makeCache(subviews: Subviews) -> [ContentView.Section: CGSize] { [:] }
    func updateCache(_ cache: inout [ContentView.Section: CGSize], subviews: Subviews) {}

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout [ContentView.Section: CGSize]) -> CGSize {
        subviews.first { $0[Screen.self].isOnShow }?.sizeThatFits(proposal) ?? proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout [ContentView.Section: CGSize]) {
        for subview in subviews {
            let (section, isOnShow) = subview[Screen.self]
            if isOnShow { cache[section] = bounds.size }
            subview.place(at: bounds.origin, proposal: ProposedViewSize(cache[section] ?? bounds.size))
        }
    }
}

/// The window's one search, which the screen on show fills (`findable`). The search itself is in the toolbar, which
/// reads it from the store.
private struct Chrome: ViewModifier {
    @Environment(Store.self) private var store
    @State private var find: Find?

    func body(content: Content) -> some View {
        content
            .onPreferenceChange(Find.Key.self) { find = $0 }
            .onChange(of: find, initial: true) {
                store.find = find
                // Another screen's search starts shut, but for one with words in it.
                let hasWords = find?.text.wrappedValue.isEmpty == false
                if store.isSearching != hasWords { store.isSearching = hasWords }
            }
    }
}

struct ContentView: View {
    enum Section: String, CaseIterable, Identifiable {
        // In the tabs' order, which the ⌘-numbers follow.
        case home = "Home", requests = "Discover", movies = "Movies", shows = "TV Shows", books = "Books", downloads = "Downloads"
        var id: Self { self }
    }

    @Environment(Store.self) private var store
    @Environment(\.openWindow) private var openWindow
    @State private var connection = Connection.shared
    /// The screens opened so far. Each is kept once built, with its scroll position and search, so going back to
    /// one shows it at once: building a screen takes several frames.
    @State private var kept: Set<Section> = []
    private static var offeredSetup = false
    /// ⌘F, while the screen on show has a search.
    private var find: (() -> Void)? {
        guard store.find != nil, !store.isAway else { return nil }
        return { store.pressFind() }
    }

    var body: some View {
        Group {
            if connection.isNeeded {
                ConnectPage()
                    .toolbar(removing: .title)
                    .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            } else {
                main
            }
        }
        .animation(Motion.layout, value: connection.isNeeded)
        .containerBackground(Look.pageColor, for: .window)
        .frame(minWidth: Look.minWidth, minHeight: Look.minHeight)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { MainWindow.shared.fit($0) }
        .task { Preview.windowAppeared() }
        .task {
            // A setup run going on, or one that didn't finish, opens its window at launch.
            Setup.shared.show = { openWindow(id: "setup") }
            await Setup.shared.attach()
            if Setup.shared.isUnfinished && !Self.offeredSetup || Preview.word("setup") != nil {
                openWindow(id: "setup")
            }
            Self.offeredSetup = true
        }
        // Setup just made this Mac the server: everything is read from it now.
        .onChange(of: connection.isLocal) { if connection.isLocal { Task { await store.refreshEverything() } } }
        .task {
            // tests/screens.py: "page:movie:68" opens that title's page, by its Radarr or Sonarr ID; "page:movie" opens
            // the newest movie's. "page:book:<id>" opens a book's, by its Audiobookshelf ID.
            guard let word = Preview.word("page") else { return }
            try? await Task.sleep(for: .seconds(1))
            if word.hasPrefix("book:") {
                store.pages.append(BookLink(id: String(word.dropFirst(5))))
                return
            }
            if LibraryStore.shared.library == nil { await LibraryStore.shared.load() }
            let parts = word.split(separator: ":"), library = LibraryStore.shared.library
            let id = parts.count > 1 ? Int(parts[1]) : nil
            if parts.first == "show", let id = id ?? library?.shows?.max(by: { ($0.added ?? 0) < ($1.added ?? 0) })?.id {
                store.pages.append(TitleLink.show(id))
            } else if parts.first == "movie", let id = id ?? library?.movies?.max(by: { ($0.added ?? 0) < ($1.added ?? 0) })?.id {
                store.pages.append(TitleLink.movie(id))
            }
        }
        .task {
            // tests/screens.py: "click:type:dune" opens the search, puts that in it and presses Return, three seconds in.
            let clicks = (Preview.word("click") ?? "").split(separator: ";")
            guard let index = clicks.firstIndex(where: { $0.hasPrefix("type:") }) else { return }
            let words = clicks[index]
            try? await Task.sleep(for: .seconds(3 + Double(index)))
            store.isSearching = true
            try? await Task.sleep(for: .seconds(0.5))
            store.find?.text.wrappedValue = String(words.dropFirst(5))
            store.find?.submit()
        }
        // In the Dock while its window is open; only in the menu bar once it is closed.
        .onAppear {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate()
            store.alert = nil     // A change that failed while no window was open is not news by now.
            store.open = openWindow
        }
        .onDisappear { Dock.update() }
        // A download that didn't finish says why, wherever the person is.
        .onChange(of: Downloaded.shared.failure) { _, failure in
            if let failure {
                store.alert = failure
                Downloaded.shared.failure = nil
            }
        }
        .asksToRemove(Bindable(Downloaded.shared).removing)
        .alert("Couldn’t Do That", isPresented: Binding(get: { store.alert != nil }, set: { if !$0 { store.alert = nil } }),
               presenting: store.alert) { _ in } message: { Text($0) }
        .alert("Can’t Read Downloads", isPresented: Bindable(Downloaded.shared).isSayingUnreadable) {} message: { Text(Downloaded.unreadable) }
        // A Play the server refused before the player window opened says why here, where it was pressed.
        .alert("Couldn’t Play This", isPresented: Binding(get: { Player.shared.unstarted != nil }, set: { if !$0 { Player.shared.unstarted = nil } }),
               presenting: Player.shared.unstarted) { _ in } message: { Text($0) }
    }

    /// The tabs and their screens, once this Mac has reached a server. While it can't be reached, the offline page is
    /// over them, on the same stack, so the screen and the pages on it are as they were left once it answers.
    @ViewBuilder private var main: some View {
        @Bindable var store = store
        let shown = store.section ?? .home
        NavigationStack(path: $store.stack) {
            ScreenStack {
                ForEach(Section.allCases.filter { kept.contains($0) || $0 == shown }) { item in
                    screen(item)
                        // Only the screen on show arrives: a hidden one moved with it costs every frame of the slide.
                        .modifier(Arriving(arrival: item == shown ? store.arrival : Arrival(number: -1), isNew: store.arrival.number > 0))
                        .environment(\.isOnShow, item == shown)
                        .layoutValue(key: ScreenStack.Screen.self, value: (item, item == shown))
                        .opacity(item == shown ? 1 : 0)
                        .zIndex(item == shown ? 1 : 0)
                        .allowsHitTesting(item == shown)
                        .disabled(item != shown)     // No keys or keyboard focus.
                        .accessibilityHidden(item != shown)
                }
            }
            // Only what changes: each write here is another pass over every kept screen, in the frames the tabs move.
            // The store empties the stack itself when the screen changes.
            .onChange(of: shown, initial: true) { if !kept.contains(shown) { kept.insert(shown) } }
            // Books on show, and the server turns out to have none. The View menu's ⌘-numbers move up with the tabs:
            // SwiftUI changes the menu's items only as it opens, so ⌘5 would still pick Books.
            .onChange(of: store.sections) {
                if !store.sections.contains(shown) { store.section = .home }
                NSApp.mainMenu?.items.compactMap(\.submenu).forEach { $0.delegate?.menuNeedsUpdate?($0) }
            }
            .modifier(Chrome())
            .navigationDestination(for: TitleLink.self) { TitlePage(page: $0).arrivesAsPage() }
            .navigationDestination(for: EpisodeLink.self) { EpisodePage(link: $0).arrivesAsPage() }
            .navigationDestination(for: BookLink.self) { BookTitlePage(id: $0.id).arrivesAsPage() }
            .navigationDestination(for: OfflinePlace.self) { _ in OfflinePage().arrivesAsPage() }
            .navigationDestination(for: OfflineShow.self) { OfflineShowPage(name: $0.name).arrivesAsPage() }
            // A page pushed over the screen says its own.
            .modifier(ToolbarOverPictures(shown: shown))
        }
        // Outside the stack, so the tabs stay on a pushed page. Every item sits on the toolbar's own glass, search and
        // the server's capsule apart, with the system's space between them. Out of reach, the server's state takes the
        // tabs' place.
        .toolbar {
            if store.isAway {
                ToolbarItem(placement: .principal) { OfflineStatus() }
            } else {
                ToolbarItem(placement: .principal) { TabBar() }
                ToolbarItem(placement: .primaryAction) { SearchButton() }
                ToolbarSpacer(.fixed, placement: .primaryAction)
                ToolbarItem(placement: .primaryAction) { ServerCapsule() }
            }
        }
        .toolbar(removing: .title)
        .focusedSceneValue(\.find, find)
        .focusedSceneValue(\.pushed, store.canGoBack)
        .focusedSceneValue(\.ahead, store.canGoForward)
        .onAppear { PageGestures.start(store) }
    }

    @ViewBuilder private func screen(_ item: Section) -> some View {
        switch item {
        case .home: HomeView()     // Says what needs attention itself, under its picture.
        case .downloads: DownloadsView()     // Has its own banner, which also says how old the list is.
        case .requests: RequestsView().underBanner()
        case .movies: LibraryView(kind: .movies).underBanner()
        case .shows: LibraryView(kind: .shows).underBanner()
        case .books: BooksView().underBanner()
        }
    }
}

/// What tests/verify.py runs: the app's own connection and types, without a window.
enum Check {
    /// Sends the request on standard input through the app's connection and prints the helper's reply.
    static func call() async {
        do {
            print(String(decoding: try await Helper.send(FileHandle.standardInput.readDataToEndOfFile(), timeout: timeout),
                         as: UTF8.self))
        } catch {
            print(error.localizedDescription)
            exit(1)
        }
    }

    /// Reads each screen's data into the app's types and prints it.
    static func read() async {
        struct Everything: Encodable {
            let downloads: DownloadList, settings: Settings, vpn: VPN, requests: RequestList, books: BookDownloads
            let library: Library
            let services: ServiceStatus
            let bookLibrary: BookLibrary
            let genres: Genres
        }
        do {
            let everything = Everything(
                downloads: try await Helper.call("downloads", timeout: timeout),
                settings: try await Helper.call("settings", timeout: timeout),
                vpn: try await Helper.call("vpn", timeout: timeout),
                requests: try await Helper.call("requests", timeout: timeout),
                books: try await Helper.call("books", timeout: timeout),
                library: try await Helper.call("library", timeout: timeout),
                services: try await Helper.call("services", timeout: timeout),
                bookLibrary: try await Helper.call("bookLibrary", timeout: timeout),
                genres: try await Helper.call("genres", timeout: timeout))
            print(String(decoding: try JSONEncoder().encode(everything), as: UTF8.self))
        } catch {
            print(error.localizedDescription)
            exit(1)
        }
    }

    /// Loads the picture IDs on standard input. Prints the ones that became pictures, and every address used.
    static func pictures() async {
        let ids = (try? JSONDecoder().decode([String].self, from: FileHandle.standardInput.readDataToEndOfFile())) ?? []
        for id in ids { await Pictures.shared.load(id) }
        let result = ["loaded": ids.filter { Pictures.shared[$0] != nil },
                      "addresses": ids.compactMap { Pictures.url($0)?.absoluteString }]
        print(String(decoding: (try? JSONEncoder().encode(result)) ?? Data(), as: UTF8.self))
    }

    private static var timeout: TimeInterval {
        ProcessInfo.processInfo.environment["MEDIA_MANAGER_TIMEOUT"].flatMap(Double.init) ?? 200
    }
}
