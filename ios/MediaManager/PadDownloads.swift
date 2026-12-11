import SwiftUI

/// Downloads on the iPad, as the Mac's: the page's title over one quiet line on how the downloads are going, with
/// Pause All. Then what is on the server, a quiet row each that swipes for Pause and Remove and opens the download's
/// page in a sheet, a failed one saying why with Search Again, and before a title is a download, what the selector is
/// doing to find it a copy; what is on this iPad,
/// as wide cards with the room left; and the finished downloads, folded away, a line each with columns. One system list,
/// with its own swipe actions and separators. The rest is in a row's menu. Offline,
/// the server's part is the quiet line, and only this iPad's downloads show.
struct PadDownloads: View {
    @Environment(Store.self) private var store
    @State private var phone = Downloaded.shared
    @State private var path = NavigationPath()
    /// Fixed when Remove is chosen, so a refresh cannot change what gets removed.
    @State private var removing: Download?
    @State private var deleting: Deletable?
    /// The download whose page is open in a sheet. "details:<n>" opens the nth on the
    /// server, for tests/phone-screens.py.
    @State private var details: Download?
    /// Kept open or folded between launches. "finished:show" starts with them open, for tests/phone-screens.py.
    @State private var showsFinished = Preview.word("finished") == "show" || UserDefaults.standard.bool(forKey: "showsFinished")
    /// The Finished list's order: newest first until another is picked in its Sort menu.
    @State private var finishedColumn = Download.Column.finished
    @State private var finishedReversed = false
    /// The list's width, for how many of the Finished columns fit.
    @State private var width: CGFloat = 900
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// What needs attention, then what is still going in queue order, then what has finished, newest first.
    private var sorted: (problems: [Download], going: [Download], finished: [Download]) {
        let newest = (store.downloads?.downloads ?? []).sorted { ($0.added, $0.hash) > ($1.added, $1.hash) }
        let going = newest.filter { $0.group == .active || $0.group == .paused }
            .sorted { ($0.queuePosition == 0 ? Int.max : $0.queuePosition) < ($1.queuePosition == 0 ? Int.max : $1.queuePosition) }
        return (newest.filter { $0.group == .problem }, going, newest.filter { $0.group == .finished })
    }

    var body: some View {
        let isOnline = Reach.shared.isOnline
        let (problems, going, finished) = isOnline ? sorted : ([], [], [])
        let rows = problems + going
        // What the person asked for, while the selector finds it a copy, as the Mac has it: after the failed imports,
        // the ones it stopped looking for and the one it is busy with; then the downloads; then the ones waiting their
        // turn, or for a copy to turn up.
        let looking = isOnline ? store.downloads?.looking ?? [] : []
        let stopped = isOnline ? store.downloads?.stoppedLooking ?? [] : []
        let first = stopped + looking.filter(\.isWorking), later = looking.filter { !$0.isWorking }
        NavigationStack(path: $path) {
            ScrollViewReader { proxy in
                List {
                    OfflineNote(margin: PadLook.page)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                    if store.downloads != nil, isOnline {
                        header(going, looking: looking)
                            .listRowInsets(.horizontal, PadLook.page)
                            .listRowSeparator(.hidden)
                    }
                    if !first.isEmpty || !rows.isEmpty || !later.isEmpty {
                        Section {
                            ForEach(problems, id: \.hash) { row($0) }
                            ForEach(first, id: \.id) { row($0) }
                            ForEach(going, id: \.hash) { row($0) }
                            ForEach(later, id: \.id) { row($0) }
                        } header: {
                            Text("On \(Helper.serverName)").font(.title2.bold()).foregroundStyle(.primary).padding(.horizontal, Self.headerInset)
                        }
                    }
                    OnThisIPad()
                        .listRowInsets(EdgeInsets(top: PadLook.section / 2, leading: 0, bottom: PadLook.section / 2, trailing: 0))
                        .listRowSeparator(.hidden)
                        .id("device")
                    if !finished.isEmpty { finishedSection(finished) }
                }
                .listStyle(.plain)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                .animation(reduceMotion ? nil : .smooth, value: rows.map(\.hash) + (first + later).map(\.id))
                .task {
                    // "section:device" scrolls to this iPad's downloads, for tests/phone-screens.py, and
                    // "section:finished" to the finished ones.
                    guard let section = Preview.word("section"), ["device", "finished"].contains(section) else { return }
                    try? await Task.sleep(for: .seconds(4))
                    proxy.scrollTo(section, anchor: section == "finished" ? .top : .center)
                }
            }
            .overlay {
                if !isOnline {
                    if OnThisIPad.isEmpty { NothingDownloaded() }
                } else if store.downloads == nil, phone.waiting.isEmpty, phone.titles.isEmpty {
                    if let failure = store.downloadsFailure {
                        ContentUnavailableView(store.server.title, systemImage: "exclamationmark.triangle",
                                               description: Text(failure))
                    } else {
                        ProgressView()
                    }
                }
            }
            .refreshable { await store.pulled { await store.loadDownloads() } }
            .confirmationDialog(removing.map { "Remove “\($0.shortTitle)” from Downloads?" } ?? "",
                                isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                                presenting: removing) { download in
                Button("Remove from Downloads", role: .destructive) { send("remove", [download]) }
            } message: { download in
                Text(download.removalMessage)
            }
            .deletes($deleting)
            .serverItem()
            .libraryDestinations()
            .sheet(item: $details) { shown in
                NavigationStack {
                    DownloadPage(hash: shown.hash) { title in
                        switch title {
                        case .movie(let movie): path.append(movie)
                        case .show(let show): path.append(show)
                        }
                    }
                }
                .presentationSizing(.page)     // A page, as a title's request sheet is, not a small card the poster fills.
            }
            .onChange(of: store.downloads == nil, initial: true) {
                guard details == nil, let n = Preview.number("details"), store.downloads != nil else { return }
                let (problems, going, _) = sorted
                if (problems + going).indices.contains(n - 1) { details = (problems + going)[n - 1] }
            }
        }
        .environment(\.openTitle) { path.append($0) }
        .pageHistory($path)
    }

    /// The title, how many are downloading and about when they will all be done, how many the selector is finding a copy
    /// of, what is coming to this iPad, and Pause All or Resume All. Downloads that are complete are left alone: the
    /// finish rule would stop or share them again. "Nothing downloading" only when nothing is.
    private func header(_ going: [Download], looking: [Finding]) -> some View {
        let unfinished = going.filter(\.isUnfinished)
        let running = unfinished.filter { !$0.paused }, stopped = unfinished.filter(\.paused)
        let here = phone.waiting.count
        var parts: [String] = []
        if !running.isEmpty {
            parts.append("\(running.count) downloading")
            if let longest = running.map(\.secondsLeft).max(), longest > 0 {
                parts.append("done in about " + runtime(max(Int(longest / 60), 1)))
            }
        }
        if !looking.isEmpty { parts.append("\(looking.count) finding a copy") }
        if here > 0 { parts.append("\(here) coming to this iPad") }
        if !stopped.isEmpty { parts.append("\(stopped.count) paused") }
        return VStack(alignment: .leading, spacing: 6) {
            Text("Downloads").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
            HStack(alignment: .firstTextBaseline) {
                Text(!parts.isEmpty ? parts.joined(separator: " · ") : ServerParts.shared.has("vpn") ? "Nothing downloading" : ServerParts.shared.cannotDownload)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer(minLength: 12)
                if !running.isEmpty {
                    allButton("Pause All", symbol: "pause.fill") { send("pause", running) }
                } else if !stopped.isEmpty {
                    allButton("Resume All", symbol: "play.fill") { send("resume", stopped) }
                }
            }
        }
        .padding(.vertical, 8)
    }

    private func allButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.body.weight(.medium)).contentShape(.rect)
        }
        .buttonStyle(Pressable())
    }

    private func row(_ download: Download) -> some View {
        Button { details = download } label: {
            PadServerRow(download: download, picture: picture(download)) {
                Task { await store.change("searchAgain", ["hash": download.hash]) }
            }
        }
        .buttonStyle(.plain)
        .listRowInsets(.horizontal, PadLook.page)
        .swipeActions(edge: .leading) {
            if download.isUnfinished {
                if download.paused {
                    Button("Resume", systemImage: "play.fill") { send("resume", [download]) }.tint(.green)
                } else {
                    Button("Pause", systemImage: "pause.fill") { send("pause", [download]) }.tint(.orange)
                }
            }
        }
        .swipeActions(edge: .trailing) {
            Button("Remove", systemImage: "xmark") { removing = download }.tint(.red)
        }
        .contextMenu { actions(for: download) }
        .id(download.hash)
    }

    /// A title the selector is finding a copy of, which opens its page when the library has it.
    private func row(_ title: Finding) -> some View {
        opening(title.picture) { PadFindingRow(finding: title, picture: picture(poster: title.picture)) }
            .listRowInsets(.horizontal, PadLook.page)
    }

    /// A section title's own inset, past the plain list's margin, to line up with the rows and the page's other titles.
    private static let headerInset = PadLook.page - 20

    /// Kind goes first, below landscape width, as the picture already shows it: an iPad held upright leaves the names
    /// room.
    private var finishedColumns: [Download.Column] {
        Download.Column.allCases.filter { column in
            switch column {
            case .kind: width >= 900
            case .status: width >= 520
            default: true
            }
        }
    }

    @ViewBuilder private func finishedSection(_ finished: [Download]) -> some View {
        Section {
            if showsFinished {
                let columns = finishedColumns
                ForEach(Download.sorted(finished, by: finishedColumn, reversed: finishedReversed), id: \.hash) { download in
                    finishedRow(download, columns: columns)
                }
            }
        } header: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Finished").font(.title2.bold()).foregroundStyle(.primary)
                Text(finished.count, format: .number).font(.title3).foregroundStyle(.secondary)
                Spacer()
                if let days = store.settings?.clearFinishedDays, days > 0 {
                    Text("Cleared \(days) days after they finish").font(.subheadline).foregroundStyle(.tertiary)
                        .padding(.trailing, 8)
                }
                if showsFinished {
                    Menu {
                        Picker("Sort By", selection: $finishedColumn) {
                            ForEach(finishedColumns, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        Toggle("Reverse Order", isOn: $finishedReversed)
                    } label: {
                        Label("Sort", systemImage: "arrow.up.arrow.down")
                    }
                    .font(.body)
                }
                Button(showsFinished ? "Hide" : "Show") {
                    withAnimation(reduceMotion ? nil : .smooth) { showsFinished.toggle() }
                    UserDefaults.standard.set(showsFinished, forKey: "showsFinished")
                }
                .font(.body)
            }
            .textCase(nil)
            .padding(.horizontal, Self.headerInset)
        }
        .id("finished")
    }

    /// A finished download on one line, which opens its movie's or show's page when the library has it, else its own,
    /// swipes for Remove and has the rest in its menu.
    private func finishedRow(_ download: Download, columns: [Download.Column]) -> some View {
        opening(store.pictures[download.hash], else: { details = download }) {
            PadFinishedRow(download: download, picture: picture(download), columns: columns)
        }
        .navigationLinkIndicatorVisibility(.hidden)     // Its chevron would push only some rows' columns aside.
        .listRowInsets(.horizontal, PadLook.page)
        .swipeActions(edge: .trailing) {
            Button("Remove", systemImage: "xmark") { removing = download }.tint(.red)
        }
        .contextMenu { actions(for: download) }
        .id(download.hash)
    }

    // MARK: Actions

    @ViewBuilder private func actions(for download: Download) -> some View {
        // Resume leaves a finished download alone, as Resume All does: it would start sharing it again.
        if !download.paused {
            Button("Pause", systemImage: "pause.fill") { send("pause", [download]) }
        } else if !download.isComplete {
            Button("Resume", systemImage: "play.fill") { send("resume", [download]) }
        }
        if download.queuePosition > 0 {
            Divider()
            Button("Move to Top of Queue", systemImage: "arrow.up.to.line") { send("move", [download], ["to": "top"]) }
            Button("Move to Bottom of Queue", systemImage: "arrow.down.to.line") { send("move", [download], ["to": "bottom"]) }
        }
        Divider()
        Button("Show Details", systemImage: "info.circle") { details = download }
        Divider()
        Button("Remove from Downloads…", systemImage: "minus.circle") { removing = download }
        Button("Delete…", systemImage: "trash", role: .destructive) { deleting = .download(hash: download.hash) }
    }

    private func send(_ action: String, _ downloads: [Download], _ more: [String: Any] = [:]) {
        guard !downloads.isEmpty else { return }
        Task { await store.change(action, more.merging(["hashes": downloads.map(\.hash)]) { $1 }) }
    }

    /// The library's backdrop for the movie or show, else the poster, shown whole on a blur of itself.
    private func picture(_ download: Download) -> String? { picture(poster: store.pictures[download.hash]) }

    private func picture(poster: String?) -> String? {
        let backdrop = store.movie(picture: poster)?.backdrop ?? store.show(picture: poster)?.backdrop
        return backdrop.map { "wide:" + $0 } ?? poster
    }

    /// A row that opens the movie or show its picture belongs to, when it is in the library, else does `otherwise`, if
    /// anything.
    @ViewBuilder private func opening(_ picture: String?, else otherwise: (() -> Void)? = nil,
                                      @ViewBuilder row: () -> some View) -> some View {
        if let movie = store.movie(picture: picture) {
            NavigationLink(value: movie, label: row).buttonStyle(.plain)
        } else if let show = store.show(picture: picture) {
            NavigationLink(value: show, label: row).buttonStyle(.plain)
        } else if let otherwise {
            Button(action: otherwise, label: row).buttonStyle(.plain)
        } else {
            row()
        }
    }
}

/// Each column's width: the name takes the room the others leave.
private enum PadFinishedWidth {
    static func of(_ column: Download.Column) -> CGFloat? {
        switch column {
        case .name: nil
        case .kind: 96
        case .size: 84
        case .finished: 118
        case .status: 134
        }
    }

    static let picture: CGFloat = 56
}

/// A finished download on one line: a small picture and the name, what it is, its size, when it finished and where it
/// is ("In your library", "Sharing").
private struct PadFinishedRow: View {
    let download: Download
    let picture: String?
    let columns: [Download.Column]

    var body: some View {
        HStack(spacing: 16) {
            ForEach(columns, id: \.self) { column in
                if column == .name {
                    HStack(spacing: 12) {
                        Artwork(id: picture, title: download.title, symbol: download.symbol, aspect: 16.0 / 9, radius: 5)
                            .frame(width: PadFinishedWidth.picture)
                        Text(download.title).font(.subheadline.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text(words(column))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .monospacedDigit()
                        .frame(width: PadFinishedWidth.of(column), alignment: column == .size ? .trailing : .leading)
                }
            }
        }
        .frame(minHeight: 48)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private func words(_ column: Download.Column) -> String {
        switch column {
        case .name: download.title
        case .kind: download.kindName
        case .size: fileSize(download.size)
        case .finished: download.finishedAt.formatted(.dateTime.month(.abbreviated).day().year())
        case .status: download.detail
        }
    }
}

/// A download on the server: its picture, its name, what it is, a thin bar, and how far along with the time left. A
/// failed one says why in amber, with its one button, Search Again.
private struct PadServerRow: View {
    let download: Download
    let picture: String?
    let searchAgain: () -> Void

    private var isProblem: Bool { download.group == .problem }

    /// What it is; once it has the whole file, where it is; why it failed.
    private var line: String {
        if isProblem { return download.problemWords }
        return download.isComplete ? [download.detail, fileSize(download.size)].joined(separator: " · ") : download.facts
    }

    var body: some View {
        HStack(spacing: 16) {
            Artwork(id: picture, title: download.title, symbol: download.symbol, aspect: 16.0 / 9, radius: 8)
                .frame(width: 96)
            VStack(alignment: .leading, spacing: 3) {
                Text(download.shortTitle).font(.headline).lineLimit(1)
                Text(line)
                    .font(.subheadline)
                    .foregroundStyle(isProblem ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    .lineLimit(1)
                    .monospacedDigit()
                if !download.isComplete, !isProblem {
                    Progress(fraction: max(download.progress, 0.01), tint: download.isMoving ? .primary : .secondary)
                        .frame(maxWidth: 560)
                        .padding(.top, 9)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(.vertical, 12)
        .frame(minHeight: 80)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var trailing: some View {
        if isProblem {
            if download.kind == .movie || download.kind == .tv {
                Button("Search Again", action: searchAgain)
                    .font(.subheadline.weight(.medium))
                    .buttonStyle(.glass)
            }
        } else if !download.isComplete {
            VStack(alignment: .trailing, spacing: 2) {
                Text(download.percent).font(.headline)
                Text(download.left).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            .monospacedDigit()
        }
    }
}

/// A title the selector is finding a copy of, before it is a download, as a download's row: its picture, its name, the
/// episodes, and what the selector is doing ("Trying 3 copies · 12 MB/s", "Waiting its turn"), with a small spinner
/// while it works on this one. One it stopped looking for says why in amber.
private struct PadFindingRow: View {
    let finding: Finding
    let picture: String?

    var body: some View {
        HStack(spacing: 16) {
            Artwork(id: picture, title: finding.title, symbol: finding.symbol, aspect: 16.0 / 9, radius: 8)
                .frame(width: 96)
            VStack(alignment: .leading, spacing: 3) {
                Text(finding.title).font(.headline).lineLimit(1)
                if !finding.facts.isEmpty {
                    Text(finding.facts).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Text(finding.isStopped && !finding.reason.isEmpty ? "Stopped looking: " + finding.reason : finding.words)
                    .font(.subheadline)
                    .foregroundStyle(finding.isStopped ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    .lineLimit(1)
                    .monospacedDigit()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if finding.isWorking {
                ProgressView().controlSize(.small).accessibilityHidden(true)
            }
        }
        .padding(.vertical, 12)
        .frame(minHeight: 80)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// What is downloading to this iPad and what it keeps, as wide cards, with the room left on it. One coming says how it
/// is going and, fainter, what the server is making of it; a kept one plays from its file, and a book kept by its ebook
/// alone opens in the reader. Downloads, and offline Home too.
struct OnThisIPad: View {
    @Environment(Store.self) private var store
    @State private var removing: Downloaded.Title?
    @State private var reading: Reader.Book?

    /// Whether there is nothing to show.
    static var isEmpty: Bool {
        let downloads = Downloaded.shared
        return downloads.waiting.isEmpty && downloads.arrivals.isEmpty && downloads.titles.isEmpty && downloads.ebooksAlone.isEmpty
    }

    var body: some View {
        let downloads = Downloaded.shared
        let coming = downloads.waiting + downloads.arrivals.map(\.waiting)
        let titles = downloads.titles.sorted { $0.added > $1.added }
        let ebooks = downloads.ebooksAlone
        let failed = failed
        if !coming.isEmpty || !titles.isEmpty || !ebooks.isEmpty || !failed.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text("On This iPad").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Spacer()
                    if let free { Text(fileSize(free) + " free").foregroundStyle(.secondary).monospacedDigit() }
                }
                .padding(.horizontal, PadLook.page)
                if !coming.isEmpty || !titles.isEmpty || !ebooks.isEmpty { shelf(coming: coming, titles: titles, ebooks: ebooks) }
                if !failed.isEmpty { didntFinish(failed) }
            }
            .fullScreenCover(item: $reading) { _ in ReaderScreen() }
            .onChange(of: reading) { if let reading { Task { await Reader.shared.open(reading) } } }
            .confirmationDialog("Remove “\(removing?.kept.title ?? "")” from this iPad?",
                                isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                                presenting: removing) { title in
                Button("Remove Download", role: .destructive) { downloads.remove(title) }
            } message: { _ in
                Text("Downloading it again takes about as long as it did the first time. It stays on \(Helper.serverName).")
            }
        }
    }

    private func shelf(coming: [Downloaded.Waiting], titles: [Downloaded.Title], ebooks: [BookLibrary.Book]) -> some View {
        let downloads = Downloaded.shared
        return Shelf(spacing: 18, margin: PadLook.page) {
            // Apart from the kept ones: a title moving from one list to the other kept the old card's words.
            ForEach(coming, id: \.id) { wanted in
                let (name, episode) = Self.names(wanted.title, wanted.subtitle, wanted.playable.kind)
                DeviceCard(picture: picture(wanted.playable, show: name), symbol: wanted.playable.kind.symbol,
                           title: [name, episode].filter { !$0.isEmpty }.joined(separator: " · "),
                           line: downloads.status(of: wanted, short: false), note: downloads.making(of: wanted),
                           progress: progress(wanted))
                    .frame(width: PadLook.wide)
                    .contextMenu {
                        if downloads.state(of: wanted.playable) != .downloading(1) {
                            Button("Stop Download", systemImage: "stop.circle", role: .destructive) {
                                downloads.cancel(wanted.playable)
                            }
                        }
                    }
            }
            ForEach(titles) { title in
                let (name, episode) = Self.names(title.kept.title, title.kept.subtitle, title.playable.kind)
                Button { play(title) } label: {
                    DeviceCard(picture: picture(title.playable, show: name), symbol: title.playable.kind.symbol,
                               title: name,
                               line: [episode, title.kept.making?.picture ?? "", fileSize(title.bytes)]
                                   .filter { !$0.isEmpty }.joined(separator: " · "))
                }
                .waitsToPlay(over: title.playable)
                .buttonStyle(Pressable())
                .frame(width: PadLook.wide)
                .contextMenu {
                    Button("Play", systemImage: "play.fill") { play(title) }
                    Button("Remove Download…", systemImage: "minus.circle") { removing = title }
                }
            }
            ForEach(ebooks) { book in
                Button { reading = Reader.Book(book) } label: {
                    DeviceCard(picture: book.picture, symbol: "book.closed", title: book.title,
                               line: [book.author, book.ebook.map { fileSize($0.size) } ?? ""].filter { !$0.isEmpty }
                                   .joined(separator: " · "))
                }
                .buttonStyle(Pressable())
                .frame(width: PadLook.wide)
                .contextMenu {
                    Button("Read", systemImage: "book") { reading = Reader.Book(book) }
                    if let ebook = book.ebook {
                        Button("Remove Download", systemImage: "minus.circle") { Reader.shared.forget(ebook.item) }
                    }
                }
            }
        }
    }

    /// Downloads that failed, the latest try of each, leaving out what the person stopped
    /// themselves and what has come since.
    private var failed: [Downloaded.Missed] {
        let downloads = Downloaded.shared
        var seen = Set<String>()
        return downloads.missed.filter {
            $0.words != "Stopped" && downloads.state(of: $0.waiting.playable) == .none && seen.insert($0.waiting.id).inserted
        }
    }

    /// Quiet rows at the end, each saying why, with Retry; Remove takes one off.
    private func didntFinish(_ failed: [Downloaded.Missed]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Didn’t Finish").font(.headline).foregroundStyle(.secondary).padding(.horizontal, PadLook.page).padding(.top, 10)
            ForEach(failed) { missed in
                let wanted = missed.waiting
                let (name, episode) = Self.names(wanted.title, wanted.subtitle, wanted.playable.kind)
                HStack(spacing: 16) {
                    Artwork(id: picture(wanted.playable, show: name), title: name, symbol: wanted.playable.kind.symbol,
                            aspect: 16.0 / 9, radius: 8)
                        .frame(width: 96)
                    VStack(alignment: .leading, spacing: 3) {
                        Text([name, episode].filter { !$0.isEmpty }.joined(separator: " · ")).font(.headline).lineLimit(1)
                        Text(missed.words).font(.subheadline).foregroundStyle(.orange).lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Retry") { retry(missed) }.buttonStyle(.glass)
                }
                .padding(.horizontal, PadLook.page)
                .padding(.vertical, 12)
                .contentShape(.rect)
                .swipeActions(edge: .trailing) {
                    Button("Remove", systemImage: "xmark", role: .destructive) { Downloaded.shared.forget(missed) }
                }
                .contextMenu {
                    Button("Retry", systemImage: "arrow.clockwise") { retry(missed) }
                    Button("Remove", systemImage: "xmark", role: .destructive) { Downloaded.shared.forget(missed) }
                }
            }
        }
    }

    private func retry(_ missed: Downloaded.Missed) {
        let wanted = missed.waiting
        Downloaded.shared.forget(missed)
        Downloaded.shared.download(wanted.playable, title: wanted.title, subtitle: wanted.subtitle, language: wanted.language,
                                   height: wanted.height ?? 0)
    }

    /// The room left on this iPad.
    private var free: Int? {
        (try? URL.homeDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage.map(Int.init)
    }

    private func progress(_ wanted: Downloaded.Waiting) -> Double? {
        let downloads = Downloaded.shared
        guard case .downloading(let fraction) = downloads.state(of: wanted.playable), !downloads.waitsForWiFi else { return nil }
        return fraction
    }

    private func play(_ title: Downloaded.Title) {
        Task { await Player.shared.play(title.playable, fromStart: false) }
    }

    /// The library's backdrop for the movie or the show, else its poster.
    private func picture(_ playable: Playable, show: String) -> String? {
        let backdrop = playable.kind == .movie ? store.library?.movies?.first { String($0.tmdbId) == playable.id }?.backdrop
                                               : store.show(picture: playable.picture)?.backdrop
        return backdrop.map { "wide:" + $0 } ?? playable.picture
    }

    /// A movie's name; an episode's show, with "S1 E3", from the "Slow Horses · S1 E3" it was kept with.
    static func names(_ title: String, _ subtitle: String, _ kind: Playable.Kind) -> (String, String) {
        guard kind != .movie, let split = subtitle.range(of: " · ", options: .backwards) else { return (title, "") }
        return (String(subtitle[..<split.lowerBound]), String(subtitle[split.upperBound...]))
    }
}

/// A wide card with how far along across the foot of its picture, a quiet line under its name and, fainter, a note.
private struct DeviceCard: View {
    let picture: String?
    let symbol, title, line: String
    var note: String?
    var progress: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Artwork(id: picture, title: title, symbol: symbol, aspect: 16.0 / 9, radius: 12)
                .overlay(alignment: .bottom) { if let progress { PictureBar(fraction: progress, radius: 12) } }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.medium)).lineLimit(1)
                Text(line).font(.footnote).foregroundStyle(.secondary).lineLimit(1).monospacedDigit()
                if let note, !note.isEmpty {
                    Text(note).font(.caption).foregroundStyle(.tertiary).lineLimit(2).monospacedDigit()
                }
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}
