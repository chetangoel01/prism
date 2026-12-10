import SwiftUI

/// The Downloads tab.
struct DownloadsScreen: View {
    var body: some View {
        NavigationStack { DownloadsList().libraryDestinations() }
    }
}

/// Every download: what the server is downloading, problems first, and before a title is a download, what the selector
/// is doing to find it a copy; what is downloading to this phone; and the history,
/// newest first: what the server finished, while qBittorrent still lists it, and what came to this phone or didn't, and
/// why. The server is read every 5 seconds while it is on screen, as the Mac reads it. A download on the server opens
/// its own page, with every control and what is known about it; a finished one opens its movie or
/// show, when the library has it.
struct DownloadsList: View {
    @Environment(Store.self) private var store
    @State private var phone = Downloaded.shared
    /// A download's page opened from a menu, or by "details:<n>", for tests/phone-screens.py:
    /// the nth download on the server.
    @State private var opened: String?

    var body: some View {
        ScrollViewReader { scroller in
            List {
                if Reach.shared.isOnline {
                    server
                } else {
                    OfflineNote().listRowInsets(EdgeInsets()).listRowBackground(Color.clear)     // The server's part.
                }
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
        .navigationDestination(for: DownloadRoute.self) { DownloadPage(hash: $0.hash) }
        .navigationDestination(item: $opened) { DownloadPage(hash: $0) }
        .onChange(of: store.downloads == nil, initial: true) {
            // In the Mac's and the iPad's order, so the number picks the same download on each: what failed, then the
            // queue, then what isn't in it.
            guard opened == nil, let n = Preview.number("details"), let all = store.downloads?.downloads else { return }
            let shown = all.filter { $0.group == .problem } + all.filter { $0.group == .active || $0.group == .paused }
                .sorted { ($0.queuePosition == 0 ? Int.max : $0.queuePosition, $0.hash) < ($1.queuePosition == 0 ? Int.max : $1.queuePosition, $1.hash) }
            if shown.indices.contains(n - 1) { opened = shown[n - 1].hash }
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
            if store.downloads == nil {
                if let failure = store.downloadsFailure {
                    Text(failure).foregroundStyle(.secondary)
                } else {
                    ProgressView().frame(maxWidth: .infinity)
                }
            } else if problems.isEmpty, going.isEmpty, finding.isEmpty, later.isEmpty {
                Text(!ServerParts.shared.has("vpn") ? ServerParts.shared.cannotDownload : ServerParts.shared.has("books")
                     ? "Requested movies, shows and books download here." : "Requested movies and shows download here.").foregroundStyle(.secondary)
            }
            ForEach(finding) { title in
                opening(title.picture) { FindingRow(finding: title) }
            }
            ForEach(problems + going) { download in
                NavigationLink(value: DownloadRoute(hash: download.hash)) {
                    DownloadRow(download: download, picture: store.pictures[download.hash])
                }
                .swipeActions(edge: .leading) {
                    if download.isUnfinished {
                        if download.paused {
                            Button("Resume", systemImage: "play.fill") { change("resume", download) }.tint(.green)
                        } else {
                            Button("Pause", systemImage: "pause.fill") { change("pause", download) }.tint(.orange)
                        }
                    }
                }
                .swipeActions(edge: .trailing) { remove(download) }
                .contextMenu {
                    if download.isUnfinished {
                        if download.paused {
                            Button("Resume", systemImage: "play.fill") { change("resume", download) }
                        } else {
                            Button("Pause", systemImage: "pause.fill") { change("pause", download) }
                        }
                    }
                    remove(download)
                }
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

    private func change(_ action: String, _ download: Download) {
        Task { await store.change(action, ["hashes": [download.hash]]) }
    }

    /// Takes it off qBittorrent's list; its files stay.
    private func remove(_ download: Download) -> some View {
        Button("Remove from Downloads", systemImage: "xmark", role: .destructive) { change("remove", download) }
    }

    // MARK: This phone

    /// What is coming to this phone; with nothing coming and nothing on it yet, how to get something. What is on it is
    /// in the history.
    @ViewBuilder private var thisDevice: some View {
        let coming = phone.waiting + phone.arrivals.map(\.waiting)
        if !coming.isEmpty || phone.titles.isEmpty {
            Section("To This \(UIDevice.current.model)") {
                if coming.isEmpty {
                    Text("Download a movie or an episode from its page to watch it without \(Helper.serverName).").foregroundStyle(.secondary)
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
        let finished = Reach.shared.isOnline ? (store.downloads?.downloads ?? []).filter { $0.group == .finished }.map(Past.server) : []
        let past = (finished + phone.titles.map(Past.kept) + phone.missed.map(Past.missed)).sorted { $0.date > $1.date }
        Section {
            if past.isEmpty {
                Text("Nothing yet").foregroundStyle(.secondary)
            }
            ForEach(past) { item in
                switch item {
                case .server(let download):
                    // Its movie or show, when the library has it; else its own page, as a book's.
                    opening(store.pictures[download.hash], else: DownloadRoute(hash: download.hash)) {
                        DownloadRow(download: download, picture: store.pictures[download.hash], showsWhen: true)
                    }
                    .swipeActions { remove(download) }
                    .contextMenu {
                        Button("Download Details", systemImage: "info.circle") { opened = download.hash }
                        remove(download)
                    }
                case .kept(let title):
                    opening(title.picture) {
                        TitleRow(picture: title.picture, title: title.kept.title, subtitle: title.kept.subtitle,
                                 symbol: symbol(title.playable), detail: "On this \(UIDevice.current.model) · \(fileSize(title.bytes))")
                    }
                    .contextMenu {
                        Button("Play", systemImage: "play.fill") { Task { await Player.shared.play(title.playable, fromStart: false) } }
                        Button("Remove Download", systemImage: "trash", role: .destructive) { phone.remove(title) }
                    }
                case .missed(let missed):
                    opening(missed.waiting.picture) {
                        TitleRow(picture: missed.waiting.picture, title: missed.waiting.title, subtitle: missed.waiting.subtitle,
                                 symbol: symbol(missed.waiting.playable),
                                 detail: missed.words == "Stopped" ? "Stopped" : "Didn’t download. " + missed.words,
                                 isProblem: missed.words != "Stopped")
                    }
                }
            }
        } header: {
            Text("History")
        } footer: {
            if let days = store.settings?.clearFinishedDays, days > 0, !finished.isEmpty {
                Text("Finished downloads on \(Helper.serverName) leave this list \(days) days after they finish.")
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
        if download.group == .problem { return download.messages.first ?? download.detail }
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
                    Progress(fraction: progress, tint: isPaused ? .secondary : .accentColor)
                }
                Text(detail).font(.caption).foregroundStyle(isProblem ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    .lineLimit(2).monospacedDigit()
                if let note, !note.isEmpty {
                    Text(note).font(.caption2).foregroundStyle(.secondary).lineLimit(2).monospacedDigit()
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
