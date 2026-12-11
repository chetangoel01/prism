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

    var server: ServerState { ServerState(downloads: downloadsError, services: services) }
}

/// The screens, as macOS's own tabs in the middle of the toolbar, on its glass: the system draws them and moves the
/// selection between them. Downloads carries a count after its name, inside the glass, only
/// while something needs the person.
///
/// A click moves the selection in one pass and the screen in the next. Building a screen holds the main thread for
/// 50–200 ms on an M1, and in the same pass the control's own move waited for it, so the selection landed late.
struct TabBar: View {
    @Environment(Store.self) private var store
    @State private var chosen = ContentView.Section.home

    var body: some View {
        let needs = store.problems.count(where: \.badges)
        HStack(spacing: 0) {
            Picker("Screen", selection: $chosen) {
                ForEach(Array(store.sections.enumerated()), id: \.element) { index, item in
                    Text(item.rawValue).tag(item).help("\(item.rawValue) (⌘\(index + 1))")
                }
            }
            .pickerStyle(.tabs)
            .buttonBorderShape(.capsule)
            .labelsHidden()
            .fixedSize()
            // Its room kept while there is nothing to count, so a count coming doesn't move the tabs.
            Group {
                Button { chosen = .downloads } label: {
                    Text(needs, format: .number)
                        .font(.system(size: 10, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .frame(minWidth: 17, minHeight: 17)
                        .background(.red, in: .capsule)
                        .padding(.trailing, 6)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help("Downloads (⌘\((store.sections.firstIndex(of: .downloads) ?? 0) + 1))")
                .accessibilityLabel("Downloads, \(needs) need attention")
            }
            .opacity(needs > 0 ? 1 : 0)
            .disabled(needs == 0)
            .accessibilityHidden(needs == 0)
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

extension Store {
    /// The search field is open in the toolbar, not just its button.
    var isSearchOpen: Bool { isSearching || find?.text.wrappedValue.isEmpty == false }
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
    @FocusState private var isFocused: Bool

    var body: some View {
        if let find = store.find {
            Group {
                if store.isSearchOpen {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField(find.prompt, text: find.text)
                            .textFieldStyle(.plain)
                            .focused($isFocused)
                            .onSubmit { find.submit() }
                            .onExitCommand {
                                find.text.wrappedValue = ""
                                store.isSearching = false
                            }
                        if !find.text.wrappedValue.isEmpty {
                            Button("Clear", systemImage: "xmark.circle.fill") { find.text.wrappedValue = "" }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .font(.system(size: 13))
                    .padding(.horizontal, 4)
                    .frame(width: fieldWidth)
                    .onAppear { isFocused = true }
                    .onChange(of: store.findPresses) { isFocused = true }
                    .onChange(of: isFocused) { if !isFocused, find.text.wrappedValue.isEmpty { store.isSearching = false } }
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
        let isShrunk = MainWindow.shared.shrinksServer(searchIsOpen: store.isSearchOpen)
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
        // Calm offline: what is on this Mac still plays. Docker stopped needs attention.
        if let status = store.server.status {
            return (status, store.server == .dockerDown ? .orange : Reach.shared.isOnline ? .red : .secondary)
        }
        let tint: Color = store.problems.contains { $0.place == .server } ? .orange : .green
        // An old speed would look current.
        guard let list = store.list, store.failure == nil else { return (Helper.serverName, store.list == nil ? .secondary : tint) }
        return (list.downloadSpeed > 0 ? "↓ " + speed(list.downloadSpeed) : ServerParts.shared.resting, tint)
    }
}

/// What the server is doing, in the system's own popover with its own glass, type and controls: its speeds, the last
/// ten minutes of downloading, the speed limit, the VPN, the drive's free space, then only what needs
/// attention, and the way to the rest.
private struct ServerPopover: View {
    let close: () -> Void
    @Environment(Store.self) private var store
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if !Reach.shared.isOnline {
                if let since = Reach.shared.since { Text(lastAnswered(since)).foregroundStyle(.secondary) }
            } else if store.failure != nil {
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
                row("Drive") { Text("\(fileSize(list.freeSpace)) free").foregroundStyle(.secondary) }
            }
            ForEach(store.problems.filter { $0.place == .server }) { problem in
                row {
                    Label(problem.name, systemImage: "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.multicolor)
                } value: {
                    Text(problem.state).foregroundStyle(Look.amber)
                }
                .help(problem.detail)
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
            Circle().fill(!Reach.shared.isOnline ? Color.secondary : isOnline ? .green : .red).frame(width: 6, height: 6)
            Text(isOnline ? "Online" : "Offline").foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    /// "↓ 15.3 MB/s", with the upload speed beside it.
    private func speeds(_ list: DownloadList) -> some View {
        let parts = fileSize(list.downloadSpeed).split(separator: " ")
        return HStack(alignment: .firstTextBaseline, spacing: 4) {
            if list.downloadSpeed > 0, parts.count == 2 {
                Text("↓ " + parts[0]).font(.title.weight(.semibold))
                Text(parts[1] + "/s").foregroundStyle(.secondary)
            } else {
                Text(ServerParts.shared.resting).font(.title.weight(.semibold))
            }
            Spacer()
            if list.uploadSpeed > 0 {
                Text("↑ " + speed(list.uploadSpeed)).foregroundStyle(.secondary)
            }
        }
        .monospacedDigit()
        .contentTransition(.numericText())
        .animation(Motion.layout, value: list.downloadSpeed)
        .accessibilityElement(children: .combine)
    }

    private func row(_ title: String, @ViewBuilder value: () -> some View) -> some View {
        row { Text(title) } value: { value() }
    }

    private func row(@ViewBuilder title: () -> some View, @ViewBuilder value: () -> some View) -> some View {
        HStack(spacing: 12) {
            title()
            Spacer(minLength: 12)
            value()
        }
        .lineLimit(1)
        .frame(minHeight: 22)
    }

    @ViewBuilder private var vpn: some View {
        if let vpn = store.vpn {
            if !vpn.healthy {
                Text("Not connected").foregroundStyle(Look.amber)
            } else if !vpn.protected {
                Text("Needs checking").foregroundStyle(Look.amber)
            } else {
                Text(vpn.location.isEmpty ? vpn.country : vpn.location).foregroundStyle(.secondary)
            }
        } else {
            ProgressView().controlSize(.small)
        }
    }
}

/// Server Details: the VPN, the speed limits, then every part of the stack and the indexers, in a window of its own.
struct ServerDetails: View {
    @Environment(Store.self) private var store

    var body: some View {
        ScrollViewReader { scroller in
            Form {
                if ServerParts.shared.has("vpn") {
                    VPNSettings()
                    if let settings = store.settings {
                        LimitSettings(settings: settings)
                    } else if store.failure == nil {
                        Section("Speed Limits") { ProgressView().controlSize(.small).frame(maxWidth: .infinity) }
                    }
                }
                ServiceSections(scroller: scroller)
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 460, idealWidth: 540, minHeight: 360, idealHeight: 720)
        .task(id: store.reloads) { await store.readSettings() }
        .onAppear {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate()
        }
        .onDisappear { Dock.update() }
    }
}
