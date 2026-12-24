import SwiftUI

// The main window's frame: the tabs in the middle of its toolbar, search and the server's capsule on its right, and
// what needs attention (Glance.swift), which Home, the capsule's popover and the Downloads tab share.

extension Store {
    /// Downloads that didn't import, titles the selector stopped looking for and the list's warnings, then the stack's
    /// parts and indexers (Problem.all, in Glance.swift). Nothing while the server isn't answering: the capsule says
    /// so, and old states would look current.
    var problems: [Problem] {
        server == .notAnswering ? [] : Problem.all(downloads: failure == nil ? list : nil, services: services)
    }

    /// How it last answered, which the window's screens go by. Out of reach they stay as they were, under the offline page.
    var server: ServerState { ServerState(downloads: downloadsError, services: services) }

    /// How it answers now, for what shows while it is out of reach too: the menu bar item, Settings and Server Details.
    var serverNow: ServerState { isAway ? .notAnswering : server }

    /// Why the menu bar item has nothing current to show.
    var outage: String? { away ?? (server == .dockerDown ? server.title : failure) }

    /// Why nothing of the server's own can be read or changed now, on Settings: it is out of reach.
    var away: String? { isAway ? Helper.Failure.noAnswer.localizedDescription : nil }
}

/// The screens, as macOS's own tabs in the middle of the toolbar, on its glass: the system draws them and moves the
/// selection between them. Downloads carries a red dot on its corner, only while something needs the person.
///
/// A click moves the selection in one pass and the screen in the next. Building a screen holds the main thread for
/// 50–200 ms on an M1, and in the same pass the control's own move waited for it, so the selection landed late.
struct TabBar: View {
    @Environment(Store.self) private var store
    @State private var chosen = ContentView.Section.home

    var body: some View {
        let needs = store.problems.count(where: \.badges)
        Picker("Screen", selection: $chosen) {
            ForEach(Array(store.sections.enumerated()), id: \.element) { index, item in
                Text(item.rawValue).tag(item).help("\(item.rawValue) (⌘\(index + 1))")
            }
        }
        .pickerStyle(.tabs)
        .buttonBorderShape(.capsule)
        .labelsHidden()
        .fixedSize()
        // A dot at the corner of Downloads, the last tab, inside the glass (which cuts off anything past its edge). It
        // takes no room, so the tabs stay where they are when it comes and goes, and a click on it reaches the tab.
        .overlay(alignment: .topTrailing) {
            if needs > 0 {
                Circle().fill(.red).frame(width: 7, height: 7)
                    .offset(x: -7, y: 8)
                    .allowsHitTesting(false)
                    .accessibilityLabel("Downloads, \(needs) need attention")
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { MainWindow.shared.tabs = $0 }
        .onChange(of: chosen) { _, now in
            guard store.section != now else { return }
            // The next turn of the main run loop, once the control has drawn its new selection.
            DispatchQueue.main.async { if chosen == now, store.section != now { store.section = now } }
        }
        // ⌘1–⌘6, the View menu, Home's links and the menu bar move the screen themselves.
        .onChange(of: store.section ?? .home, initial: true) { _, now in if chosen != now { chosen = now } }
    }
}

extension MainWindow {
    /// The toolbar's room right of the tabs, which keep to its middle, for the search and the server's capsule.
    var room: CGFloat { width / 2 - tabs / 2 - 30 }
    /// The server's capsule shows only its dot while the search is open, where its words
    /// would leave the field too narrow.
    func shrinksServer(searchIsOpen: Bool) -> Bool { searchIsOpen && room - 12 - server < 120 }
}

/// A search button that opens a search field in its place, for the screen on show. Hidden where there is nothing to
/// search. ⌘F opens it too.
struct SearchButton: View {
    @Environment(Store.self) private var store

    var body: some View {
        if let find = store.find {
            Group {
                if store.isSearching {
                    SearchField(find: find, text: find.text)
                        .id(find.id)     // Each screen's own.
                } else {
                    // The toolbar's own button: its size, its glass and its space from the next item are the system's. The
                    // same one on every screen, so a tab switch doesn't build it again.
                    Button("Search", systemImage: "magnifyingglass") { store.isSearching = true }
                        .help(find.prompt + " (⌘F)")
                }
            }
        }
    }
}

/// The open field. It holds the binding to the screen's words itself: read through the store, they stay as they were when
/// the screen came on show.
private struct SearchField: View {
    let find: Find
    @Binding var text: String
    @Environment(Store.self) private var store
    @State private var clicks: Any?

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(find.prompt, text: $text)
                .textFieldStyle(.plain)
                .onSubmit { find.submit() }
                .onExitCommand {
                    text = ""
                    store.isSearching = false
                }
            if !text.isEmpty {
                Button("Clear", systemImage: "xmark.circle.fill") {
                    text = ""
                    takeKeyboard()
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 4)
        .frame(width: fieldWidth)
        .onAppear {
            // Not for words that come back with their screen: a key pressed there would replace them.
            if text.isEmpty { takeKeyboard() }
            // A click anywhere else closes the field while it is empty.
            clicks = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
                if text.isEmpty, let item = parts?.item,
                   event.window != item.window || !item.bounds.contains(item.convert(event.locationInWindow, from: nil)) {
                    store.isSearching = false
                }
                return event
            }
        }
        .onDisappear { clicks.map(NSEvent.removeMonitor) }
        .onChange(of: store.findPresses) { takeKeyboard() }
    }

    /// AppKit's way, once the field is in the window: a FocusState neither moves the keyboard to a field in the toolbar nor
    /// notices it there.
    private func takeKeyboard() {
        Task {
            if let field = parts?.field { field.window?.makeFirstResponder(field) }
        }
    }

    /// The toolbar's item that this is in, and its text field. In full screen the toolbar is in a window of its own, so an
    /// event's window doesn't lead here, and another of the app's windows may be in front: the main one is found by name.
    private var parts: (item: NSView, field: NSTextField)? {
        func editable(_ view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable { return field }
            return view.subviews.lazy.compactMap(editable).first
        }
        let window = NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true }
        for item in window?.toolbar?.items.compactMap(\.view) ?? [] {
            if let field = editable(item) { return (item, field) }
        }
        return nil
    }

    /// What is left beside the tabs and the server's capsule, or its dot.
    private var fieldWidth: CGFloat {
        let window = MainWindow.shared
        let server = window.shrinksServer(searchIsOpen: true) ? 36 : window.server
        return min(230, max(80, window.room - 12 - server))
    }
}

/// The server at a glance: green while it answers, with the download speed or Idle, red while it doesn't. Amber while
/// a part of it needs attention. A click opens the popover.
struct ServerCapsule: View {
    @Environment(Store.self) private var store
    @State private var isOpen = false

    var body: some View {
        let (words, tint) = state
        let isShrunk = MainWindow.shared.shrinksServer(searchIsOpen: store.isSearching)
        // The toolbar's own button, as the search beside it is.
        Button { isOpen.toggle() } label: {
            HStack(spacing: 6) {
                Circle().fill(tint).frame(width: 7, height: 7)
                if !isShrunk {
                    Text(words)
                        .font(.system(size: 13, weight: .medium))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .animation(Motion.layout, value: words)
                }
            }
            // As wide as its words make it, for the search field beside it to know (system margins included).
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if !isShrunk { MainWindow.shared.server = $0 + 24 } }
        }
        .popover(isPresented: $isOpen, arrowEdge: .bottom) { ServerPopover { isOpen = false }.environment(store) }
        .help(Helper.serverName)
        .accessibilityLabel("\(Helper.serverName), " + words)
        .task {
            // tests/screens.py: "popover:1" opens it, and prints its window's number on the next line.
            guard Preview.word("popover") != nil else { return }
            try? await Task.sleep(for: .seconds(11))     // A few readings for the graph.
            isOpen = true
            try? await Task.sleep(for: .seconds(1))
            if let window = NSApp.windows.first(where: { $0.className.contains("Popover") }) {
                print(window.windowNumber)
                fflush(stdout)
            }
        }
    }

    private var state: (String, Color) {
        if let status = store.server.status { return (status, store.server == .dockerDown ? .orange : .red) }
        let tint: Color = store.problems.contains { $0.place == .server } ? .orange : .green
        // An old speed would look current.
        guard let list = store.list, store.failure == nil else { return (Helper.serverName, store.list == nil ? .secondary : tint) }
        return (list.downloadSpeed > 0 ? "↓ " + speed(list.downloadSpeed) : ServerParts.shared.resting, tint)
    }
}

/// What the server is doing, in the system's own popover with its own type and controls: its speeds, the last ten minutes
/// of downloading, the speed limit, the VPN, the drive's free space, then only what needs attention, and the way to the
/// rest.
private struct ServerPopover: View {
    let close: () -> Void
    @Environment(Store.self) private var store
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if store.failure != nil {
                // Only when it says more than the header and the rows below do.
                if store.server != .dockerDown, let detail = ServerState.detail(store.downloadsError) {
                    Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            } else if let list = store.list {
                // qBittorrent runs only behind the VPN: without one, nothing downloads.
                let downloads = ServerParts.shared.has("vpn")
                if downloads {
                    speeds(list)
                    // Nothing to draw for ten minutes of nothing.
                    if store.history.contains(where: { $0.speed > 0 }) {
                        SpeedGraph(samples: store.history).frame(height: 44)
                    }
                }
                Divider()
                if downloads {
                    row("Speed Limit") {
                        SpeedLimitPicker()
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .fixedSize()
                            .disabled(store.settings == nil || store.isChanging)
                    }
                    row("VPN") { vpn }
                }
                row("Drive") { Text("\(fileSize(list.freeSpace)) free") }
            }
            ForEach(store.problems.filter { $0.place == .server }) { problem in
                row(problem.name) { trouble(problem.state) }.help(problem.detail)
            }
            Divider()
            HStack {
                Spacer()
                Button("Server Details…") {
                    close()
                    openWindow(id: "server")
                }
            }
        }
        .padding(16)
        .frame(width: 320)
        // Nearly solid, out to the popover's edges and into its arrow: its small words are lost on clear glass over a
        // page's picture, most of all in light.
        .background { Look.raised.opacity(0.88).padding(-60) }
        .task {
            async let vpn: Void = store.readVPN()
            async let services: Void = store.readServices()
            async let settings: Void = store.readSettings()
            _ = await (vpn, services, settings)
        }
    }

    /// Its name, and whether it answers.
    private var header: some View {
        let isOnline = store.server != .notAnswering
        return HStack(spacing: 6) {
            Text(Helper.serverName).font(.headline)
            Spacer()
            Circle().fill(isOnline ? .green : .red).frame(width: 6, height: 6)
            Text(isOnline ? "Online" : "Offline")
        }
        .accessibilityElement(children: .combine)
    }

    /// "↓ 15.3 MB/s", with the upload speed beside it.
    private func speeds(_ list: DownloadList) -> some View {
        let parts = fileSize(list.downloadSpeed).split(separator: " ")
        return HStack(alignment: .firstTextBaseline, spacing: 4) {
            if list.downloadSpeed > 0, parts.count == 2 {
                Text("↓ " + parts[0]).font(.title.weight(.semibold))
                Text(parts[1] + "/s")
            } else {
                Text(ServerParts.shared.resting).font(.title.weight(.semibold))
            }
            Spacer()
            if list.uploadSpeed > 0 {
                Text("↑ " + speed(list.uploadSpeed))
            }
        }
        .monospacedDigit()
        .contentTransition(.numericText())
        .animation(Motion.layout, value: list.downloadSpeed)
        .accessibilityElement(children: .combine)
    }

    private func row(_ title: String, @ViewBuilder value: () -> some View) -> some View {
        HStack(spacing: 12) {
            Text(title)
            Spacer(minLength: 12)
            value()
        }
        .lineLimit(1)
        .frame(minHeight: 22)
    }

    private func trouble(_ words: String) -> some View { Outcome(words).fontWeight(.semibold) }

    @ViewBuilder private var vpn: some View {
        if store.vpnIsUnknown {
            Text("Unknown")
        } else if let vpn = store.vpn {
            if let words = vpn.trouble { trouble(words) } else { Text(vpn.place).help(vpn.place) }
        } else {
            ProgressView().controlSize(.small)
        }
    }
}

/// Server Details: the VPN, the speed limits, then every part of the stack and the indexers, in a window of its own. Out
/// of reach it says only that: what the server last said would look current.
struct ServerDetails: View {
    @Environment(Store.self) private var store

    var body: some View {
        Group {
            if store.isAway {
                ServerAway().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { scroller in
                    Form {
                        if ServerParts.shared.has("vpn") {
                            VPNSettings()
                            if let settings = store.settings {
                                LimitSettings(settings: settings)
                            } else if store.outage == nil {
                                Section("Speed Limits") { ProgressView().controlSize(.small).frame(maxWidth: .infinity) }
                            }
                        }
                        ServiceSections(scroller: scroller)
                    }
                }
                .formStyle(.grouped)
            }
        }
        .frame(minWidth: 460, idealWidth: 540, minHeight: 360, idealHeight: 720)
        .task(id: store.reloads) { await store.readSettings() }
        .onAppear {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate()
        }
        .onDisappear { Dock.update() }
    }
}
