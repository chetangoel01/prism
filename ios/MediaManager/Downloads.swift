import SwiftUI

/// The Downloads tab.
struct DownloadsScreen: View {
    @State private var path = NavigationPath()
    @Environment(Store.self) private var store

    var body: some View {
        NavigationStack(path: $path) { DownloadsList(path: $path).libraryDestinations() }
            .opensTitles(on: $path)
            // The one a tapped notification is about.
            .onChange(of: store.following, initial: true) {
                guard case .download(let hash) = store.following else { return }
                store.followed()
                path = NavigationPath([DownloadRoute(hash: hash)])
            }
    }
}

/// Every download: what the server is downloading, problems first, and before a title is a download, what the selector
/// is doing to find it a copy; what is downloading to this phone; and the history,
/// newest first: what the server finished, while qBittorrent still lists it, and what came to this phone or didn't, and
/// why. The server is read every 5 seconds while it is on screen, as the Mac reads it. A download on the server opens
/// its own page, with every control and what is known about it; a finished one opens its movie or
/// show, when the library has it.
struct DownloadsList: View {
    @Binding var path: NavigationPath
    @Environment(Store.self) private var store
    @State private var phone = Downloaded.shared

    var body: some View {
        ScrollViewReader { scroller in
            List {
                server
                thisDevice.id("device")
                history.id("history")
            }
            .task {
                // "section:device" scrolls to this phone's downloads, for tests/phone-screens.py, and
                // "section:history" to the history, with when each finished.
                guard let section = Preview.word("section"), ["device", "history"].contains(section) else { return }
                try? await Task.sleep(for: .seconds(4))
                scroller.scrollTo(section, anchor: section == "history" ? .top : .center)
            }
        }
        .onChange(of: store.downloads == nil, initial: true) {
            // tests/phone-screens.py: "details:<n>" opens the nth download on the server. In the Mac's and the iPad's
            // order, so the number picks the same download on each: what failed, then the queue, then what isn't in it.
            guard path.isEmpty, let n = Preview.number("details"), let all = store.downloads?.downloads else { return }
            let shown = all.filter { $0.group == .problem } + all.filter { $0.group == .active || $0.group == .paused }
                .sorted { ($0.queuePosition == 0 ? Int.max : $0.queuePosition, $0.hash) < ($1.queuePosition == 0 ? Int.max : $1.queuePosition, $1.hash) }
            if shown.indices.contains(n - 1) { path.append(DownloadRoute(hash: shown[n - 1].hash)) }
        }
        .navigationTitle("Downloads")
        .serverItem()
        .refreshable { await store.pulled { await store.loadDownloads() } }
        .task {
            while !Task.isCancelled {
                await store.loadDownloads()
                try? await Task.sleep(for: .seconds(5))
            }
        }
        .task { await store.loadSettings() }     // When finished downloads leave the history, under it.
    }

    // MARK: the server

    @ViewBuilder private var server: some View {
        let all = store.downloads?.downloads ?? []
        // Problems first, then what is under way, waiting or paused, and what waits for its import.
        let problems = all.filter { $0.group == .problem }
        let going = all.filter { $0.group == .active || $0.group == .paused }
            .sorted { ($0.group == .active ? 0 : 1, $0.queuePosition) < ($1.group == .active ? 0 : 1, $1.queuePosition) }
        // What the person asked for, while the selector finds it a copy: the ones it stopped looking for and the one it
        // is busy with before the downloads; the ones waiting their turn, or for a copy to turn up, after them.
        let looking = store.downloads?.looking ?? []
        let finding = (store.downloads?.stoppedLooking ?? []) + looking.filter(\.isWorking), later = looking.filter { !$0.isWorking }
        Section {
            if let words = store.withoutDocker ?? (store.downloads == nil ? store.downloadsFailure : nil) {
                Text(words).foregroundStyle(.secondary)
            } else if store.downloads == nil {
                ProgressView().frame(maxWidth: .infinity)
            } else if problems.isEmpty, going.isEmpty, finding.isEmpty, later.isEmpty {
                Text(!ServerParts.shared.has("vpn") ? ServerParts.shared.cannotDownload
                     : "Requested \(ServerParts.shared.requestable.lowercased()) download here.").foregroundStyle(.secondary)
            }
            ForEach(finding) { title in
                opening(title.picture) { FindingRow(finding: title) }
            }
            ForEach(problems + going) { download in
                NavigationLink(value: DownloadRoute(hash: download.hash)) {
                    DownloadRow(download: download, picture: store.pictures[download.hash])
                }
                .modifier(DownloadActions(download: download))
            }
            ForEach(later) { title in
                opening(title.picture) { FindingRow(finding: title) }
            }
        } header: {
            Text("Downloading to \(Helper.serverName)")
        } footer: {
            if let list = store.downloads {
                Text(([list.downloadSpeed > 0 ? "\(speed(list.downloadSpeed)) in all" : ""] + ["\(fileSize(list.freeSpace)) free on \(Helper.serverName)"])
                    .filter { !$0.isEmpty }.joined(separator: " · "))
            }
        }
    }

    // MARK: This phone

    /// What is coming to this phone; with nothing coming and nothing on it yet, how to get something. What is on it is
    /// in the history.
    @ViewBuilder private var thisDevice: some View {
        let coming = phone.waiting + phone.arrivals.map(\.waiting)
        if !coming.isEmpty || phone.titles.isEmpty {
            Section("To This \(UIDevice.current.model)") {
                if coming.isEmpty {
                    Text("Download \(keepable) from its page to play it without \(Helper.serverName).").foregroundStyle(.secondary)
                }
                ForEach(coming) { wanted in
                    let isFinishing = phone.state(of: wanted.playable) == .downloading(1)
                    opening(wanted.picture) {
                        TitleRow(picture: wanted.picture, title: wanted.title, subtitle: wanted.subtitle, symbol: symbol(wanted.playable),
                                 detail: phone.status(of: wanted, short: false), note: phone.making(of: wanted), progress: progress(wanted))
                    }
                    .swipeActions {
                        if !isFinishing {
                            Button("Stop", systemImage: "stop.circle", role: .destructive) { phone.cancel(wanted.playable) }
                        }
                    }
                    .contextMenu {
                        if !isFinishing {
                            Button("Stop Download", systemImage: "stop.circle", role: .destructive) { phone.cancel(wanted.playable) }
                        }
                    }
                }
            }
        }
    }

    private func progress(_ wanted: Downloaded.Waiting) -> Double? {
        guard case .downloading(let fraction) = phone.state(of: wanted.playable), fraction < 1, !phone.waitsForWiFi else { return nil }
        return fraction
    }

    private func symbol(_ playable: Playable) -> String { playable.kind.symbol }

    /// "a movie, an episode or a book": what this phone can keep, of the kinds of media the server is for.
    private var keepable: String {
        let names = [("movies", "a movie"), ("shows", "an episode"), ("books", "a book")]
            .filter { ServerParts.shared.offers($0.0) }.map(\.1)
        guard let last = names.last else { return "a title" }
        return names.count > 1 ? names.dropLast().joined(separator: ", ") + " or " + last : last
    }

    // MARK: History

    private enum Past: Identifiable {
        case server(Download), kept(Downloaded.Title), missed(Downloaded.Missed)

        var id: String {
            switch self {
            case .server(let download): "server:" + download.hash
            case .kept(let title): "kept:" + title.id
            case .missed(let missed): "missed:" + missed.id
            }
        }

        /// When a download to the server finished (from an older helper, when it was added).
        var date: Date {
            switch self {
            case .server(let download): download.finishedAt
            case .kept(let title): title.added
            case .missed(let missed): missed.date
            }
        }
    }

    @ViewBuilder private var history: some View {
        let finished = (store.downloads?.downloads ?? []).filter { $0.group == .finished }.map(Past.server)
        let past = (finished + phone.titles.map(Past.kept) + phone.missed.map(Past.missed)).sorted { $0.date > $1.date }
        // "Nothing yet" only once the server has said so.
        if store.downloads != nil || !past.isEmpty {
            Section {
                if past.isEmpty {
                    Text("Nothing yet").foregroundStyle(.secondary)
                }
                ForEach(past) { row($0) }
            } header: {
                Text("History")
            } footer: {
                if let days = store.settings?.clearFinishedDays, days > 0, !finished.isEmpty {
                    Text("Finished downloads on \(Helper.serverName) leave this list \(days) days after they finish.")
                }
            }
        }
    }

    @ViewBuilder private func row(_ item: Past) -> some View {
        switch item {
        case .server(let download):
            // Its movie or show, when the library has it; else its own page, as a book's.
            opening(store.pictures[download.hash], else: DownloadRoute(hash: download.hash)) {
                DownloadRow(download: download, picture: store.pictures[download.hash], showsWhen: true)
            }
            .modifier(DownloadActions(download: download) { path.append(DownloadRoute(hash: download.hash)) })
        case .kept(let title):
            opening(title.picture) {
                TitleRow(picture: title.picture, title: title.kept.title, subtitle: title.kept.subtitle,
                         symbol: symbol(title.playable), detail: "On this \(UIDevice.current.model) · \(fileSize(title.bytes))")
            }
            .modifier(RemovingMenu(name: title.name, swipes: true) { phone.remove(title) } items: {
                Button("Play", systemImage: "play.fill") { Task { await Player.shared.play(title.playable, fromStart: false) } }
            })
        case .missed(let missed):
            opening(missed.waiting.picture) {
                TitleRow(picture: missed.waiting.picture, title: missed.waiting.title, subtitle: missed.waiting.subtitle,
                         symbol: symbol(missed.waiting.playable),
                         detail: missed.words == "Stopped" ? "Stopped" : "Didn’t download. " + missed.words,
                         isProblem: missed.words != "Stopped")
            }
        }
    }

    /// A row that opens the movie or show its picture belongs to, when it is in the library, else `otherwise`, if any.
    @ViewBuilder private func opening(_ picture: String?, else otherwise: DownloadRoute? = nil,
                                      @ViewBuilder row: () -> some View) -> some View {
        if let movie = store.movie(picture: picture) {
            NavigationLink(value: movie, label: row)
        } else if let show = store.show(picture: picture) {
            NavigationLink(value: show, label: row)
        } else if let otherwise {
            NavigationLink(value: otherwise, label: row)
        } else {
            row()
        }
    }
}

/// What a download's row does besides opening, on the iPhone and the iPad: Pause or Resume and Remove as it is swiped,
/// and the rest in its menu. Remove asks on the row itself, unless the download has finished; Delete always does.
struct DownloadActions: ViewModifier {
    let download: Download
    /// For a row whose tap opens something else: the download's own page.
    var showDetails: (() -> Void)?
    @Environment(Store.self) private var store
    @State private var isRemoving = false
    @State private var deleting: Deletable?

    func body(content: Content) -> some View {
        content
            .swipeActions(edge: .leading) {
                if download.isUnfinished {
                    if download.paused {
                        Button("Resume", systemImage: "play.fill") { send("resume") }.tint(.green)
                    } else {
                        Button("Pause", systemImage: "pause.fill") { send("pause") }.tint(.orange)
                    }
                }
            }
            .swipeActions(edge: .trailing) { Button("Remove", systemImage: "xmark", action: remove).tint(.red) }
            .contextMenu { menu }
            .confirmationDialog(download.removalQuestion, isPresented: $isRemoving, titleVisibility: .visible) {
                Button("Remove from Downloads", role: .destructive) { send("remove") }
            } message: {
                Text(download.removalMessage)
            }
            .deletes($deleting)
    }

    @ViewBuilder private var menu: some View {
        // Resume leaves a finished download alone, as Resume All does: it would start sharing it again.
        if !download.paused {
            Button("Pause", systemImage: "pause.fill") { send("pause") }
        } else if !download.isComplete {
            Button("Resume", systemImage: "play.fill") { send("resume") }
        }
        if download.queuePosition > 0 {
            Divider()
            Button("Move to Top of Queue", systemImage: "arrow.up.to.line") { send("move", ["to": "top"]) }
            Button("Move to Bottom of Queue", systemImage: "arrow.down.to.line") { send("move", ["to": "bottom"]) }
        }
        if let showDetails {
            Divider()
            Button("Show Details", systemImage: "info.circle", action: showDetails)
        }
        Divider()
        Button(download.removeTitle, systemImage: "minus.circle", action: remove)
        Button("Delete…", systemImage: "trash", role: .destructive) { deleting = .download(hash: download.hash) }
    }

    /// Off qBittorrent's list; its files stay.
    private func remove() {
        if download.asksToRemove { isRemoving = true } else { send("remove") }
    }

    private func send(_ action: String, _ more: [String: Any] = [:]) {
        Task { await store.change(action, more.merging(["hashes": [download.hash]]) { $1 }) }
    }
}

/// A download to the server: its poster, title, how far it is, how fast it goes and the
/// time left, or what it waits for.
struct DownloadRow: View {
    let download: Download
    let picture: String?
    /// In the history: when a finished one finished.
    var showsWhen = false

    var body: some View {
        TitleRow(picture: picture, title: download.title, subtitle: nil, symbol: download.symbol, detail: detail,
                 progress: download.isUnfinished ? download.progress : nil, isPaused: download.paused,
                 isProblem: download.group == .problem, square: download.kind == .audiobook)
    }

    private var detail: String {
        if download.group == .problem { return download.problemWords }
        if download.isComplete {
            let when = showsWhen && download.group == .finished ? download.finishedAt.formatted(.dateTime.month(.abbreviated).day()) : ""
            return [fileSize(download.size), download.detail, when].filter { !$0.isEmpty }.joined(separator: " · ")
        }
        if download.paused { return "Paused · \(download.amount)" }
        // The detail is the speed and the time left, or what it waits for: queued, waiting for peers, the import.
        return [download.amount, download.detail].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// A title the selector is finding a copy of, before it is a download: "Trying 3 copies · 12 MB/s", "Waiting its turn",
/// with a small spinner while the selector works on it. One it stopped looking for says why, in orange.
struct FindingRow: View {
    let finding: Finding

    var body: some View {
        TitleRow(picture: finding.picture, title: finding.title, subtitle: finding.facts, symbol: finding.symbol,
                 detail: finding.isStopped && !finding.reason.isEmpty ? "Stopped looking: " + finding.reason : finding.words,
                 isProblem: finding.isStopped, isWorking: finding.isWorking)
    }
}

/// A poster beside a title, with a progress bar, a line of detail and, under it, a quieter note.
private struct TitleRow: View {
    let picture: String?
    let title: String
    let subtitle: String?
    let symbol: String
    let detail: String
    /// What the server is doing to a download coming to this phone.
    var note: String?
    var progress: Double?
    var isPaused = false
    var isProblem = false
    var square = false
    /// Busy without a fraction to show: a small spinner at the end.
    var isWorking = false

    var body: some View {
        HStack(spacing: 12) {
            Artwork(id: picture, title: "", symbol: symbol, aspect: square ? 1 : 2.0 / 3, radius: 5).frame(width: 44)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline.weight(.medium)).lineLimit(2)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                if let progress {
                    Progress(fraction: progress, tint: isPaused ? .secondary : .accentColor, name: "Downloaded")
                }
                Facts(detail).font(.caption).foregroundStyle(isProblem ? AnyShapeStyle(Color.amber) : AnyShapeStyle(.secondary))
                    .lineLimit(2).monospacedDigit()
                if let note, !note.isEmpty {
                    Facts(note).font(.caption2).foregroundStyle(.secondary).lineLimit(2).monospacedDigit()
                }
            }
            if isWorking {
                Spacer(minLength: 0)
                ProgressView().controlSize(.small).accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
