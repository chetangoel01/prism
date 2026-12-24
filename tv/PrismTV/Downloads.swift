import SwiftUI

/// What the server is downloading and finding copies of, problems first, then what finished while qBittorrent still
/// lists it. Read every 3 seconds while it shows. A download pauses, resumes or comes off the list from its menu; its
/// files stay, as a TV deletes nothing.
struct DownloadsScreen: View {
    @Environment(Store.self) private var store
    @Environment(\.scenePhase) private var phase
    @State private var chosen: Download?
    @State private var removing: Download?
    private let player = Player.shared

    private var all: [Download] { store.downloads?.downloads ?? [] }
    /// Problems first, then what is under way, then what waits or is paused, each in qBittorrent's order.
    private var underWay: [Download] {
        let problems = all.filter { $0.group == .problem }
        let going: [Download] = all.filter { $0.group == .active || $0.group == .paused }.sorted { a, b in
            let first = a.group == .active ? 0 : 1, second = b.group == .active ? 0 : 1
            return first != second ? first < second : a.queuePosition < b.queuePosition
        }
        return problems + going
    }
    private var finished: [Download] { all.filter { $0.group == .finished }.sorted { $0.finishedAt > $1.finishedAt } }
    private var looking: [Finding] { store.downloads?.looking ?? [] }
    /// What the selector stopped looking for and the one it works on, before the downloads.
    private var finding: [Finding] { (store.downloads?.stoppedLooking ?? []) + looking.filter(\.isWorking) }
    /// Those waiting their turn, after them.
    private var later: [Finding] { looking.filter { !$0.isWorking } }

    var body: some View {
        let all = self.all, finished = self.finished, finding = self.finding, later = self.later
        NavigationStack {
            VStack(alignment: .leading, spacing: 20) {
                // The page's title, with how fast it all goes and the room left under it, as on the other TVs: above
                // the list, where a section's header would be dimmed.
                VStack(alignment: .leading, spacing: 6) {
                    Text("Downloading to \(Helper.serverName)").font(.title2.bold())
                    if let list = store.downloads {
                        Text(facts([list.downloadSpeed > 0 ? "\(speed(list.downloadSpeed)) in all" : "",
                                    list.freeSpace > 0 ? "\(fileSize(list.freeSpace)) free on \(Helper.serverName)" : ""]))
                            .font(.callout).monospacedDigit().opacity(0.75)
                    }
                }
                .padding(.horizontal, 20)
                List {
                    Section {
                        ForEach(finding) { findingRow($0) }
                        ForEach(underWay) { download in
                            Button { chosen = download } label: { DownloadLine(download: download, picture: store.pictures[download.hash]) }
                        }
                        ForEach(later) { findingRow($0) }
                    }
                    if !finished.isEmpty {
                        Section("Finished") {
                            ForEach(finished) { download in
                                Button { chosen = download } label: { DownloadLine(download: download, picture: store.pictures[download.hash]) }
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: 1400)
            .frame(maxWidth: .infinity)
            .overlay {
                if store.downloads == nil {
                    if let words = store.withoutDocker ?? store.downloadsFailure {
                        ContentUnavailableView("Couldn’t Read the Downloads", systemImage: "exclamationmark.triangle", description: Text(words))
                    } else {
                        ProgressView()
                    }
                } else if all.isEmpty, finding.isEmpty, later.isEmpty {
                    ContentUnavailableView("Nothing Downloading", systemImage: "arrow.down.circle",
                                           description: Text("What you request downloads here, then shows in your library."))
                }
            }
            .confirmationDialog(chosen?.shortTitle ?? "", isPresented: Binding(get: { chosen != nil }, set: { if !$0 { chosen = nil } }),
                                titleVisibility: .visible, presenting: chosen) { download in
                // Resume leaves a finished download alone: it would start sharing it again.
                if !download.paused {
                    Button("Pause") { send("pause", download) }
                } else if !download.isComplete {
                    Button("Resume") { send("resume", download) }
                }
                Button("Remove from Downloads", role: .destructive) {
                    // Once this dialog has gone: tvOS won't show the question while it still goes.
                    if download.asksToRemove { Task { @MainActor in removing = download } } else { send("remove", download) }
                }
            } message: { download in
                Text(download.group == .problem ? download.problemWords : line(download))
            }
            .alert(removing?.removalQuestion ?? "", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                   presenting: removing) { download in
                Button("Remove", role: .destructive) { send("remove", download) }
                Button("Cancel", role: .cancel) {}
            } message: { download in
                Text("Its files stay on \(Helper.serverName)’s drive."
                     + (download.kind == .audiobook || download.kind == .book ? "" : " An unfinished movie or show won’t download again by itself."))
            }
            .titleDestinations()
            // Every three seconds while it shows: not with the app away (a book can play on) or under Now Playing.
            .task(id: phase == .active && !player.isShowingBook) {
                guard phase == .active, !player.isShowingBook else { return }
                while !Task.isCancelled {
                    await store.loadDownloads()
                    try? await Task.sleep(for: .seconds(3))
                }
            }
        }
    }

    /// What the selector is finding a copy of opens its title's page, where the library or Discover has it; else it
    /// still takes the focus, so the list scrolls to it.
    @ViewBuilder private func findingRow(_ finding: Finding) -> some View {
        if let listed = finding.listed {
            NavigationLink(value: Asked(title: listed)) { FindingLine(finding: finding) }
        } else {
            Button {} label: { FindingLine(finding: finding) }
        }
    }

    private func send(_ action: String, _ download: Download) {
        Task { await store.change(action, ["hashes": [download.hash]]) }
    }
}

/// "42% of 31.2 GB · 12 MB/s · 9 min", "Paused · 42% of 31.2 GB", or for a finished one its size.
private func line(_ download: Download) -> String {
    if download.group == .problem { return download.problemWords }
    if download.isComplete { return facts([fileSize(download.size), download.detail]) }
    if download.paused { return "Paused · \(download.amount)" }
    return facts([download.amount, download.detail])
}

/// A download's poster, title, how far it is and how fast it goes.
private struct DownloadLine: View {
    let download: Download
    let picture: String?
    /// Its row has the focus, white: a problem's orange darkens to stay readable on it.
    @Environment(\.isFocused) private var isFocused

    private var problem: Color { isFocused ? Color(red: 0.62, green: 0.3, blue: 0) : .orange }

    var body: some View {
        HStack(spacing: 30) {
            Artwork(id: picture, title: "", symbol: download.symbol, aspect: download.kind == .audiobook ? 1 : 2.0 / 3, radius: 8)
                .frame(width: 70)
            VStack(alignment: .leading, spacing: 8) {
                Text(download.shortTitle).font(.headline).lineLimit(1)
                if download.isUnfinished {
                    ProgressView(value: min(max(download.progress, 0), 1)).tint(download.paused ? .gray : .accentColor)
                }
                Text(line(download)).font(.caption).monospacedDigit()
                    .foregroundStyle(download.group == .problem ? AnyShapeStyle(problem) : AnyShapeStyle(.secondary)).lineLimit(2)
            }
            Spacer(minLength: 0)
            if download.group == .problem { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(problem) }
        }
        .padding(.vertical, 8)
    }
}

/// A title the selector is finding a copy of, before it is a download: "Trying 3 copies", "Waiting its turn".
private struct FindingLine: View {
    let finding: Finding

    var body: some View {
        HStack(spacing: 30) {
            Artwork(id: finding.picture, title: "", symbol: finding.symbol, radius: 8).frame(width: 70)
            VStack(alignment: .leading, spacing: 8) {
                Text(finding.title).font(.headline).lineLimit(1)
                Text(finding.isStopped && !finding.reason.isEmpty ? "Stopped looking: " + finding.reason : finding.words)
                    .font(.caption).foregroundStyle(finding.isStopped ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary)).lineLimit(2)
            }
            Spacer(minLength: 0)
            if finding.isWorking { ProgressView() }
        }
        .padding(.vertical, 8)
    }
}
