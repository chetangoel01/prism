import SwiftUI

/// The menu bar item: its icon, and the download speed while something is downloading.
/// The menu bar draws only an image and a text, as a template, so each state has its own symbol.
struct MenuBarLabel: View {
    @Environment(Store.self) private var store
    @Environment(\.openWindow) private var openWindow
    @State private var setup = Setup.shared

    var body: some View {
        // While setup goes on, how far it has got.
        let text = setup.isGoing ? setup.progress.map(percentDone) ?? ""
            : Self.text(list: store.list, failure: store.outage)
        HStack(spacing: 4) {
            Image(systemName: setup.isGoing ? "server.rack"
                  : Self.symbol(list: store.list, server: store.serverNow, failure: store.outage, alert: store.alert))
            if !text.isEmpty { Text(text).monospacedDigit() }
        }
        .accessibilityLabel(["Prism", text].filter { !$0.isEmpty }.joined(separator: ", "))
        .onAppear { store.open = openWindow }     // For a notification clicked while no window is open.
        // For the menu's speed limit. Again when the server answers after not answering.
        .task(id: store.reloads) { await store.readSettings() }
    }

    /// The words beside the icon. Empty while nothing is downloading or the server is not answering,
    /// so an old speed never looks current.
    static func text(list: DownloadList?, failure: String?) -> String {
        guard failure == nil, let list, list.downloadSpeed > 0 else { return "" }
        return speed(list.downloadSpeed)
    }

    /// Dotted while the server is not answering, an exclamation mark while something needs attention, a change was
    /// refused or the list can't be read, filled while something downloads.
    static func symbol(list: DownloadList?, server: ServerState, failure: String?, alert: String?) -> String {
        if server == .notAnswering { return "arrow.down.circle.dotted" }
        guard let list, failure == nil else { return failure == nil ? "arrow.down.circle" : "exclamationmark.circle" }
        if alert != nil || !list.warnings.isEmpty || list.downloads.contains(where: { $0.group == .problem }) || !list.stoppedLooking.isEmpty {
            return "exclamationmark.circle"
        }
        return list.downloadSpeed > 0 ? "arrow.down.circle.fill" : "arrow.down.circle"
    }
}

/// The menu under the menu bar item, which is the system's own: what needs attention, what is downloading, what the
/// selector is finding a copy of, what is coming to this Mac, the speed limit, and the way to the window.
struct MenuBarMenu: View {
    @Environment(Store.self) private var store
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @State private var setup = Setup.shared

    // Only dividers, each after something: a Section puts a separator on both its sides, and two in a row
    // may both be drawn.
    var body: some View {
        if setup.isGoing {
            let percent = setup.progress.map { ": " + percentDone($0) } ?? ""
            Text("Setting up \(setup.name ?? "this Mac")" + percent)
            Button("Show Setup", action: showSetup)
            if setup.mode == "app" { Button("Stop Setup") { setup.stop() }.disabled(!setup.canStop) }
            Divider()
        } else if setup.isUnfinished {
            // Until setup is ready: it stopped, failed or was cut off, on a Mac with no server yet.
            Text(setup.ending == .failed ? "Setup didn’t finish" : "Setup stopped")
            if setup.mode == "app" {
                Button(setup.ending == .failed ? "Try Again" : "Carry On") {
                    Task {
                        do { try await setup.carryOn() } catch { showSetup() }
                    }
                }
            }
            Button("Show Setup", action: showSetup)
            Divider()
        }
        // A device asking to connect, first: it waits five minutes at most.
        let asking = (store.list?.joining ?? []).filter(\.isCurrent)
        ForEach(asking) { request in
            Menu {
                Button("Allow") { Task { await store.change("allow", ["id": request.id]) } }
                Button("Don’t Allow") { Task { await store.change("deny", ["id": request.id]) } }
            } label: {
                Image(systemName: request.symbol)
                Text("“\(request.name)” wants to connect")
                Text("Allow it if it shows \(request.number).")
            }
            .disabled(store.isChanging)
        }
        if !asking.isEmpty { Divider() }
        // A change the server refused while no window was open to say so.
        if let alert = store.alert {
            Text(alert)
            Button("Dismiss") { store.alert = nil }
            Divider()
        }
        if let failure = store.outage {
            if !setup.isUnfinished { Text(failure) }     // No server yet, while setup makes this Mac one.
        } else if let list = store.list {
            let listed = Self.listed(list), here = Downloaded.shared.waiting.first
            ForEach(list.warnings, id: \.self) { Text($0) }
            ForEach(listed, content: item)
            ForEach(list.finding) { finding in
                Button { show(.downloads) } label: {
                    Image(systemName: finding.isStopped ? "exclamationmark.triangle" : finding.symbol)
                    Text(Self.short(finding.title))
                    Text([finding.facts, finding.words].filter { !$0.isEmpty }.joined(separator: " · "))
                }
            }
            if let here {
                Button { show(.downloads) } label: {
                    Image(systemName: "laptopcomputer.and.arrow.down")
                    Text(Self.short(here.title))
                    Text("To this Mac · " + (Downloaded.shared.state(of: here.playable) == .waiting
                                             ? Downloaded.shared.waitingWords(for: here) : Downloaded.shared.pace.words(short: true)))
                }
            }
            if list.warnings.isEmpty && listed.isEmpty && list.finding.isEmpty && here == nil { Text("Nothing Downloading") }
            if ServerParts.shared.has("vpn") {     // qBittorrent runs only behind the VPN.
                Divider()
                SpeedLimitPicker().pickerStyle(.menu).disabled(store.settings == nil || store.isChanging)
            }
        }
        Divider()
        Button("Open Prism") { show() }
        Button("Settings…") {
            openSettings()
            NSApp.activate()
        }
        .keyboardShortcut(",")
        Divider()
        Button("Quit Prism") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }

    /// What needs attention, then what is downloading in queue order, then what is paused. Finished downloads
    /// are in the window.
    static func listed(_ list: DownloadList) -> [Download] {
        list.downloads.filter { $0.group == .problem }.sorted { $0.added > $1.added }
            + list.downloads.filter { $0.group == .active }.sorted(by: queueOrder)
            + list.downloads.filter { $0.group == .paused }.sorted(by: queueOrder)
    }

    /// A download still on its way opens a submenu to pause or resume it. Any other opens the window:
    /// Resume on a finished download would start sharing it again.
    @ViewBuilder private func item(_ download: Download) -> some View {
        // Sent by hash: the list can refresh while the menu is open.
        let hash = download.hash, action = download.paused ? "resume" : "pause"
        let title = Self.short(download.title)
        if download.isUnfinished {
            Menu {
                Button(download.paused ? "Resume" : "Pause") { Task { await store.change(action, ["hashes": [hash]]) } }
                    .disabled(store.isChanging)
                Button("Show in Prism") { show(.downloads) }
            } label: {
                Image(systemName: download.symbol)
                Text(title)
                Text(download.percent + " · " + download.status)
            }
        } else {
            Button { show(.downloads) } label: {
                Image(systemName: download.group == .problem ? "exclamationmark.triangle" : download.symbol)
                Text(title)
                Text(download.group == .problem ? download.problemWords : download.detail)
            }
        }
    }

    /// A menu grows as wide as its longest title.
    private static func short(_ title: String) -> String { title.count > 48 ? title.prefix(47) + "…" : title }

    private static func queueOrder(_ a: Download, _ b: Download) -> Bool {
        let (x, y) = (a.queuePosition == 0 ? Int.max : a.queuePosition, b.queuePosition == 0 ? Int.max : b.queuePosition)
        return (x, b.added, a.hash) < (y, a.added, b.hash)
    }

    private func showSetup() {
        openWindow(id: "setup")
        NSApp.activate()
    }

    /// The window, on this screen or where it was left.
    private func show(_ wanted: ContentView.Section? = nil) {
        if let wanted { store.show(wanted) }
        openWindow(id: "main")
        NSApp.activate()     // The window may already be open behind another app.
    }
}
