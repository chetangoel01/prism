import SwiftUI

/// Where a download's row in Downloads goes on the iPhone: its page, by hash, so the page follows each read of the list.
struct DownloadRoute: Hashable {
    let hash: String
}

/// A library title a download's page opens. The iPhone pushes it on the page's own stack; on the iPad the sheet closes
/// and Downloads pushes it.
enum DownloadTitle {
    case movie(Library.Movie), show(Library.Show)
}

/// One download on the server, opened from its row in Downloads: how it is going, and everything that can be done to
/// it. Pause or Resume; its place in the queue; its own speed limits; which of its files to download; Look for More
/// Peers; Find Another Copy; Remove and Delete. Then what is known about it: its peers and how much of the file they
/// have, its trackers, what Radarr or Sonarr downloaded it as, and the release's name. Pushed on the iPhone, a sheet on
/// the iPad. The list and the download's details are read every 3 seconds while it is on show.
struct DownloadPage: View {
    let hash: String
    /// The iPad's: closes the sheet and opens the title in Downloads. Without it, the page pushes the title itself.
    var open: ((DownloadTitle) -> Void)?
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var info: DownloadInfo?
    @State private var files: [TorrentFiles.File]?
    @State private var showsAllFiles = false
    @State private var isSending = false
    @State private var askingToRemove = false
    @State private var askingToFindAnother = false
    @State private var deleting: Deletable?
    /// When Look for More Peers last asked: it says so for half a minute after.
    @State private var askedForPeers: Date?

    private var download: Download? { store.downloads?.downloads.first { $0.hash == hash } }
    private var picture: String? { store.pictures[hash] }

    var body: some View {
        ScrollViewReader { scroller in
            List {
                if let download { content(download) }
            }
            .task(id: [info == nil, libraryTitle == nil]) {
                // tests/phone-screens.py: "scroll:files" shows the page from its files down, "scroll:end" its foot, a
                // second after the rows that come later have come: its details, and Go to Movie once the library has.
                guard let to = Preview.word("scroll"), ["files", "end"].contains(to) else { return }
                try? await Task.sleep(for: .seconds(1))
                scroller.scrollTo(to, anchor: to == "end" ? .bottom : UnitPoint(x: 0.5, y: 0.2))     // The Files title clear of the toolbar
            }
        }
        .overlay {
            if download == nil {
                if store.downloads == nil {
                    ProgressView()
                } else {
                    ContentUnavailableView("Not in Downloads", systemImage: "arrow.down.circle",
                                           description: Text("It’s no longer in \(Helper.serverName)’s list."))
                }
            }
        }
        // Its name ends under its picture, which is square for an audiobook.
        .nameInBar(download?.shortTitle ?? "", after: download?.kind == .audiobook ? 300 : 360, solid: Color(.systemGroupedBackground))
        .toolbar {
            if open != nil {
                ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } }
            }
        }
        .task(id: hash) {
            while !Task.isCancelled {
                await store.loadDownloads()
                await readDetails()
                try? await Task.sleep(for: .seconds(3))
            }
        }
        .task { await store.loadSettings() }     // How many download at once, under the queue.
    }

    @ViewBuilder private func content(_ download: Download) -> some View {
        Section {
            DetailHeader(picture: picture, title: download.shortTitle, symbol: download.symbol, facts: [download.year, download.facts],
                         aspect: download.kind == .audiobook ? 1 : 2.0 / 3, stretches: false) {
                top(download)
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        }
        if let note = download.note {
            Section { LesserNote(text: note) }
        }
        if download.isUnfinished {
            now(download)
            if download.queuePosition > 0 { queue(download) }
        } else if download.group != .problem {
            sharing(download)
        }
        // Limits do nothing once a download has finished and stopped.
        if !(download.isComplete && download.paused) { limits(download) }
        fileList(download)
        about(download)
        actions(download)
        Section {
            Button(download.removeTitle, systemImage: "minus.circle", role: .destructive) {
                if download.asksToRemove { askingToRemove = true } else { remove() }
            }
            .tint(.red)     // Its symbol too.
            .confirmationDialog(download.removalQuestion, isPresented: $askingToRemove, titleVisibility: .visible) {
                Button("Remove from Downloads", role: .destructive, action: remove)
            } message: {
                Text(download.removalMessage)
            }
            Button("Delete…", systemImage: "trash", role: .destructive) { deleting = .download(hash: download.hash) }
                .tint(.red)
                .deletes($deleting)
                .id("end")
        }
        .disabled(isSending)
    }

    // MARK: The top

    /// Under the picture: how far along with a bar and the time left, and Pause or Resume. A failed one says why, with
    /// Find Another Copy; a finished one, where it is.
    @ViewBuilder private func top(_ download: Download) -> some View {
        VStack(spacing: 18) {
            if download.group == .problem {
                Text(download.problemWords).font(.subheadline).foregroundStyle(Color.amber).multilineTextAlignment(.center)
                if download.isMovieOrShow, canFindAnother(download) { findAnother(download).buttonStyle(MainButtonStyle()) }
            } else if download.isUnfinished {
                VStack(spacing: 8) {
                    ProgressView(value: min(max(download.progress, 0), 1))
                        .tint(download.isMoving ? .primary : .secondary)
                        .accessibilityLabel("Downloaded")
                        .accessibilityValue(download.percent)
                    // Side by side, or one above the other at the largest text sizes.
                    let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 12))
                    layout {
                        Text(download.amount).frame(maxWidth: .infinity, alignment: textSize.isAccessibilitySize ? .center : .leading)
                        Text(download.left).lineLimit(1)
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                }
                Button(download.paused ? "Resume" : "Pause", systemImage: download.paused ? "play.fill" : "pause.fill") {
                    send(download.paused ? "resume" : "pause", ["hashes": [download.hash]])
                }
                .buttonStyle(MainButtonStyle())
            } else {
                Facts([download.detail, fileSize(download.size)])
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: 420)
        .padding(.bottom, 8)
        .disabled(isSending)
    }

    // MARK: How it is going

    private func now(_ download: Download) -> some View {
        Section {
            LabeledContent("Speed", value: download.isMoving ? speed(download.downloadSpeed) : download.paused ? "Paused" : download.detail)
            if let average = info?.averageSpeed, average > 0 { LabeledContent("Average Speed", value: speed(average)) }
            if download.uploadSpeed > 0 { LabeledContent("Sharing At", value: speed(download.uploadSpeed)) }
            LabeledContent("Connected To", value: download.connected(info))
            if let words = info?.availabilityWords { LabeledContent("Availability", value: words) }
            if let info, info.isIncomplete, info.lastSeenComplete > 0 {
                LabeledContent("Last Seen Whole") {
                    Text(Date(timeIntervalSince1970: TimeInterval(info.lastSeenComplete)), format: .relative(presentation: .named))
                }
            }
            if let info { LabeledContent("Downloading For", value: info.elapsedWords) }
        } header: {
            Text("Now")
        } footer: {
            if info?.isIncomplete == true {
                Text("Nobody it can reach has the whole file, so it can’t finish until someone who does comes back. Look for More Peers asks its trackers again; Find Another Copy tries another release.")
            }
        }
        .monospacedDigit()
    }

    /// For one that has the whole file: how much it has shared, and when it finished.
    private func sharing(_ download: Download) -> some View {
        Section("Sharing") {
            if download.uploadSpeed > 0 { LabeledContent("Sharing At", value: speed(download.uploadSpeed)) }
            if let info, info.uploaded > 0 { LabeledContent("Uploaded", value: fileSize(info.uploaded)) }
            LabeledContent("Ratio", value: download.ratio.formatted(.number.precision(.fractionLength(2))))
            if download.group == .finished {
                LabeledContent("Finished", value: download.finishedAt.formatted(date: .abbreviated, time: .shortened))
            }
        }
        .monospacedDigit()
    }

    // MARK: Controls

    /// Its place in qBittorrent's queue, which downloads a few at a time, and four buttons to move it.
    private func queue(_ download: Download) -> some View {
        let count = max(queued, download.queuePosition)
        // Up and down came with Dec 9's helper, as did its details.
        let moves = info == nil ? [QueueMove.top, .bottom] : QueueMove.allCases
        return Section {
            LabeledContent("Place in Queue", value: "\(download.queuePosition) of \(count)").monospacedDigit()
            HStack(spacing: 8) {
                ForEach(moves, id: \.self) { move in
                    Button {
                        send("move", ["hashes": [download.hash], "to": move.rawValue])
                    } label: {
                        VStack(spacing: 5) {
                            Image(systemName: move.symbol).font(.body.weight(.semibold))
                            Text(move.shortName).font(.caption)
                        }
                        .frame(maxWidth: .infinity, minHeight: 54)
                        .background(Color(.tertiarySystemFill), in: .rect(cornerRadius: 12, style: .continuous))
                        .contentShape(.rect)
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.primary)
                    .disabled(!move.moves(from: download.queuePosition, of: count))
                    .accessibilityLabel(move.name)
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text("Queue")
        } footer: {
            if let active = store.settings?.activeDownloads {
                Text("\(Helper.serverName) downloads \(active) at a time. The rest wait their turn in this order.")
            }
        }
        .disabled(isSending)
    }

    /// The last place taken in the queue.
    private var queued: Int { (store.downloads?.downloads ?? []).map(\.queuePosition).max() ?? 0 }

    /// Its own limits, from Unlimited to 25 MB/s, and the one it has if that isn't one of them.
    private func limits(_ download: Download) -> some View {
        Section {
            Picker("Download", selection: limit(download, upload: false)) {
                ForEach(SpeedChoices.all(with: download.downloadLimit), id: \.self) { Text(SpeedChoices.name($0)).tag($0) }
            }
            Picker("Upload", selection: limit(download, upload: true)) {
                ForEach(SpeedChoices.all(with: download.uploadLimit), id: \.self) { Text(SpeedChoices.name($0)).tag($0) }
            }
        } header: {
            Text("Speed Limit")
        } footer: {
            Text("For this download only. The limit for every download is in Settings.")
        }
        .disabled(isSending)
    }

    private func limit(_ download: Download, upload: Bool) -> Binding<Int> {
        Binding(get: { upload ? download.uploadLimit : download.downloadLimit }) { new in
            send("limitDownload", ["hash": download.hash, "download": upload ? download.downloadLimit : new,
                                   "upload": upload ? new : download.uploadLimit])
        }
    }

    /// Its files, each with a switch while there is more than one: a long list shows its first six until asked.
    @ViewBuilder private func fileList(_ download: Download) -> some View {
        if let files, !files.isEmpty {
            let shown = showsAllFiles || files.count <= 8 ? files : Array(files.prefix(6))
            Section {
                ForEach(Array(shown.enumerated()), id: \.element.id) { number, file in
                    fileRow(file, choosable: files.count > 1).id(number == 0 ? "files" : "file \(file.index)")
                }
                if shown.count < files.count {
                    Button("Show All \(files.count) Files") { withAnimation(Motion.layout) { showsAllFiles = true } }
                }
            } header: {
                Text(files.count == 1 ? "File" : "\(files.count) Files")
            } footer: {
                if files.count > 1, !download.isComplete { Text("Turn a file off to skip it. One that has finished downloading stays.") }
            }
        }
    }

    @ViewBuilder private func fileRow(_ file: TorrentFiles.File, choosable: Bool) -> some View {
        let state = file.progress >= 1 ? "Downloaded" : !file.wanted ? "Skipped"
            : percentDone(file.progress)
        let words = VStack(alignment: .leading, spacing: 2) {
            Text(file.shortName).lineLimit(2)
            Text(fileSize(file.size) + " · " + state).font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
        if choosable {
            Toggle(isOn: Binding(get: { file.wanted }) { send("chooseFiles", ["hash": hash, "indexes": [file.index], "wanted": $0]) }) {
                words
            }
            .disabled(isSending || (file.wanted && file.progress >= 1))
        } else {
            words
        }
    }

    // MARK: What is known about it

    private func about(_ download: Download) -> some View {
        Section("Information") {
            if let found = info?.foundBy { LabeledContent("Found By", value: found) }
            if let quality = info?.quality { LabeledContent("Quality", value: quality) }
            if let formats = info?.formats, !formats.isEmpty { LabeledContent("Formats", value: formats.joined(separator: ", ")) }
            if let languages = info?.languages, !languages.isEmpty {
                LabeledContent(languages.count == 1 ? "Language" : "Languages", value: languages.joined(separator: ", "))
            }
            if let trackers = info?.trackerWords { LabeledContent("Trackers", value: trackers) }
            LabeledContent("Added", value: Date(timeIntervalSince1970: TimeInterval(download.added)).formatted(date: .abbreviated, time: .shortened))
            VStack(alignment: .leading, spacing: 4) {
                Text("Release")
                Text(download.name).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
            }
            .padding(.vertical, 2)
        }
    }

    /// Look for More Peers while it is going, Find Another Copy for a movie or a show, and the title's page when the
    /// library has it.
    @ViewBuilder private func actions(_ download: Download) -> some View {
        let peers = download.isUnfinished && !download.paused && info != nil
        let another = download.isMovieOrShow && download.group != .problem && canFindAnother(download)
        let title = libraryTitle
        if peers || another || title != nil {
            Section {
                if peers {
                    let asked = askedForPeers.map { $0.timeIntervalSinceNow > -30 } ?? false
                    Button(asked ? "Asked Its Trackers for Peers" : "Look for More Peers",
                           systemImage: asked ? "checkmark" : "antenna.radiowaves.left.and.right") {
                        Task { if await change("reannounce", ["hashes": [download.hash]]) { askedForPeers = .now } }
                    }
                    .disabled(asked)
                }
                if another { findAnother(download) }
                if let title { titleLink(title) }
            }
            .disabled(isSending)
        }
    }

    /// Find Another Copy, which asks first: at the top of a failed download's page, and lower on any other's.
    private func findAnother(_ download: Download) -> some View {
        Button("Find Another Copy…", systemImage: "arrow.triangle.2.circlepath") { askingToFindAnother = true }
            .confirmationDialog(download.findAnotherQuestion, isPresented: $askingToFindAnother, titleVisibility: .visible) {
                Button("Find Another Copy", role: .destructive) {
                    Task { if await change("searchAgain", ["hash": hash]) { dismiss() } }
                }
            } message: {
                Text(download.findAnotherMessage(info))
            }
    }

    /// Radarr or Sonarr still lists it. Before its details have come, only a failed one is offered, as its row offers it.
    private func canFindAnother(_ download: Download) -> Bool { info?.canFindAnother ?? (download.group == .problem) }

    private var libraryTitle: DownloadTitle? {
        if let movie = store.movie(picture: picture) { return .movie(movie) }
        if let show = store.show(picture: picture) { return .show(show) }
        return nil
    }

    @ViewBuilder private func titleLink(_ title: DownloadTitle) -> some View {
        switch title {
        case .movie(let movie):
            if let open {
                Button("Go to Movie", systemImage: "film") { dismiss(); open(title) }
            } else {
                NavigationLink(value: movie) { Label("Go to Movie", systemImage: "film") }
            }
        case .show(let show):
            if let open {
                Button("Go to Show", systemImage: "tv") { dismiss(); open(title) }
            } else {
                NavigationLink(value: show) { Label("Go to Show", systemImage: "tv") }
            }
        }
    }

    // MARK: Talking to the server

    private func readDetails() async {
        do {
            let read: DownloadInfo = try await Helper.call("downloadInfo", ["hash": hash])
            (info, files) = (read, read.files)
        } catch where !(error is CancellationError) {
            // A helper before Dec 9 has no details: its files alone, as the Mac's sheet had them.
            if info == nil, let read: TorrentFiles = try? await Helper.call("files", ["hash": hash]) { files = read.files }
        } catch {}
    }

    /// Returns whether the server confirmed it. The list and the details are read again either way.
    private func change(_ action: String, _ fields: [String: Any]) async -> Bool {
        isSending = true
        let done = await store.change(action, fields)
        await readDetails()
        isSending = false
        return done
    }

    private func send(_ action: String, _ fields: [String: Any]) {
        Task { _ = await change(action, fields) }
    }

    private func remove() {
        Task { if await change("remove", ["hashes": [hash]]) { dismiss() } }
    }
}
