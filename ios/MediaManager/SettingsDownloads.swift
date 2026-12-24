import SwiftUI

/// This phone's downloads: the room they take, the quality Download takes, when they may use cellular data, the next
/// episode after a downloaded one, and watched ones removed by themselves.
struct DownloadSettings: View {
    @AppStorage("downloadQuality") private var quality = "ask"
    @AppStorage("downloadNextEpisode") private var nextEpisode = false
    @AppStorage("removeWatched") private var removeWatched = "never"
    @State private var space = (movies: 0, shows: 0, books: 0)
    @State private var free: Int64 = 0
    @State private var isRemovingAll = false
    /// A Remove Watched rule that would remove some at once, waiting for the person's yes,
    /// with how many it was asked with.
    @State private var asking: (rule: String, count: Int)?

    var body: some View {
        let downloads = Downloaded.shared
        let total = space.movies + space.shows + space.books
        List {
            Section {
                SpaceUsed(space: space, free: free)
            } footer: {
                // Downloaded.leaveOutOfBackups; Files: the downloads under their names in the Documents folder Finder shows.
                Text("Left out of iCloud and computer backups. With this \(Helper.device) connected to a Mac, they’re in Finder too: choose it in the sidebar, then Files. One deleted there comes off this \(Helper.device).")
            }
            Section {
                Picker("Quality", selection: $quality) {
                    Text("Ask Each Time").tag("ask")
                    Text("Best for \(Helper.device)").tag("best")
                    Text("Original").tag("original")
                    Text("1080p").tag("1080")
                    Text("720p").tag("720")
                }
                Toggle("Download over Cellular", isOn: Bindable(downloads).overCellular).tint(.green)
                Toggle(isOn: $nextEpisode) {
                    Text("Download Next Episode")
                    Text("When you finish a downloaded episode")
                }
                .tint(.green)
            } header: {
                Text("Downloading")
            } footer: {
                let best = DownloadChoice.suited == 0 ? "the original" : "\(DownloadChoice.suited)p"
                Text("Ask Each Time shows the sizes on every download. Best for \(Helper.device) is \(best), HDR kept.")
            }
            Section {
                Picker("Remove", selection: Binding(get: { removeWatched }, set: choose)) {
                    Text("Never").tag("never")
                    Text("Right Away").tag("now")
                    Text("After 1 Day").tag("1")
                    Text("After 7 Days").tag("7")
                    Text("After 30 Days").tag("30")
                }
                // On the picker, so the question points at the choice it asks about.
                .confirmationDialog(asking.map { "Remove \($0.count) watched download\($0.count == 1 ? "" : "s")?" } ?? "",
                                    isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }),
                                    titleVisibility: .visible, presenting: asking) { choice in
                    Button("Remove \(choice.count)", role: .destructive) { save(choice.rule) }
                } message: { choice in
                    Text("\(choice.count == 1 ? "It leaves" : "They leave") this \(Helper.device) only. Your place and the library stay.")
                }
            } header: {
                Text("Watched Downloads")
            } footer: {
                Text("Removed from this \(Helper.device) only. Your place and the library stay.")
            }
            Section {
                Button("Remove All Downloads…", role: .destructive) { isRemovingAll = true }
                    .disabled(total == 0)
                    .confirmationDialog("Remove all downloads from this \(Helper.device)?", isPresented: $isRemovingAll, titleVisibility: .visible) {
                        Button("Remove All", role: .destructive) {
                            downloads.removeAll()
                            measure()
                        }
                    } message: {
                        Text("\(Int64(total).formatted(.byteCount(style: .file))) comes off this \(Helper.device). Your place and the library stay.")
                    }
            }
        }
        .navigationTitle("Downloads")
        .navigationBarTitleDisplayMode(.inline)
        // Read again as downloads come and go.
        .task(id: downloads.titles.map(\.bytes).reduce(0, +)) { measure() }
        .task {
            // "remove:now" marks the first download watched once it has come and picks Right Away, for
            // tests/phone-screens.py: the question.
            guard let rule = Preview.word("remove") else { return }
            while downloads.titles.isEmpty, !Task.isCancelled { try? await Task.sleep(for: .seconds(1)) }
            for title in downloads.titles { downloads.watched(title.kept.id) }
            choose(rule)
        }
    }

    /// Saved at once when nothing would go now; else asked first.
    private func choose(_ rule: String) {
        let count = Downloaded.shared.watched(removedBy: rule).count
        if count == 0 { save(rule) } else { asking = (rule, count) }
    }

    private func save(_ rule: String) {
        removeWatched = rule
        Downloaded.shared.sweep()
        measure()
    }

    private func measure() {
        (space, free) = (Downloaded.shared.space(), Downloaded.free)
    }
}

/// How much the downloads take, by kind, against the room left on this phone, as iOS's own storage bar draws it. A kind
/// that takes none is left out.
private struct SpaceUsed: View {
    let space: (movies: Int, shows: Int, books: Int)
    let free: Int64

    var body: some View {
        let parts = [("Movies", space.movies, Color.blue), ("Shows", space.shows, Color.purple), ("Books", space.books, Color.orange)]
            .filter { $0.1 > 0 }
        let used = parts.reduce(0) { $0 + $1.1 }
        let whole = max(Double(used) + Double(free), 1)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(size(used)).font(.title2.weight(.semibold))
                Spacer()
                Text("\(size(Int(free))) free on this \(Helper.device)").font(.subheadline).foregroundStyle(.secondary)
            }
            GeometryReader { proxy in
                HStack(spacing: 2) {
                    ForEach(parts, id: \.0) { part in
                        // A sliver at least, so a kind that takes little still shows.
                        part.2.frame(width: max(proxy.size.width * Double(part.1) / whole, 4))
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.fill.tertiary)
                .clipShape(.rect(cornerRadius: 6))
            }
            .frame(height: 22)
            if !parts.isEmpty {
                Flow(spacing: 14, lineSpacing: 4) {
                    ForEach(parts, id: \.0) { part in
                        HStack(spacing: 5) {
                            Circle().fill(part.2).frame(width: 8, height: 8)
                            Text("\(part.0) \(size(part.1))")
                        }
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    private func size(_ bytes: Int) -> String { Int64(bytes).formatted(.byteCount(style: .file, spellsOutZero: false)) }
}
