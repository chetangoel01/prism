import SwiftUI

/// The page's title over one quiet line on how the downloads are going, with Pause All. Then what is on the server:
/// a row each, which opens the download's details on a click, with pause and remove under the pointer, and a failed one
/// saying why, with Find Another Copy; and before a title is a download, what the selector is doing to find it a copy.
/// Then what is on this Mac, and the finished downloads, folded away, as a list with columns. Everything else is in a
/// row's right-click menu.
struct DownloadsView: View {
    @Environment(Store.self) private var store
    @State private var search = Preview.word("search") ?? ""
    @State private var requests = RequestStore.shared
    /// Fixed when Remove is chosen, so a refresh cannot change what gets removed.
    @State private var removing: Download?
    /// The failed one that Find Another Copy asks about.
    @State private var replacing: Download?
    @State private var deleting: Deletable?
    /// The download whose files and speed limits are open in a sheet.
    @State private var details: Download?
    /// Kept open or folded between launches. tests/screens.py: "finished:show" starts with them open.
    @State private var showsFinished = Preview.word("finished") == "show" || UserDefaults.standard.bool(forKey: "showsFinished")
    /// The Finished list's order: newest first until a column's title is clicked.
    @State private var finishedOrder = (column: Download.Column.finished, reversed: false)
    @State private var height: CGFloat = 600
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// What needs attention, then what is still going in queue order, then what has finished, newest first. Only the
    /// downloads the search leaves on show, so nothing acts on a hidden one.
    private var sorted: (problems: [Download], going: [Download], finished: [Download]) {
        let newest = (store.list?.downloads ?? [])
            .filter { search.isEmpty || $0.title.localizedStandardContains(search) || $0.name.localizedStandardContains(search) }
            .sorted { ($0.added, $0.hash) > ($1.added, $1.hash) }
        let going = newest.filter { $0.group == .active || $0.group == .paused }
            .sorted { ($0.queuePosition == 0 ? Int.max : $0.queuePosition) < ($1.queuePosition == 0 ? Int.max : $1.queuePosition) }
        return (newest.filter { $0.group == .problem }, going, newest.filter { $0.group == .finished })
    }

    /// Titles the selector is finding a copy of, and the ones it stopped looking for, which need the person.
    private var finding: (looking: [Finding], stopped: [Finding]) {
        let shown = (store.list?.finding ?? []).filter { search.isEmpty || $0.title.localizedStandardContains(search) }
        return (shown.filter { !$0.isStopped }, shown.filter(\.isStopped))
    }

    /// Movies in the library whose 4K copy the selector is still looking for, while it isn't looking at this moment:
    /// then they have their own row.
    private var waiting: [RequestList.Looking] {
        let finding = Set((store.list?.finding ?? []).map(\.id))
        return requests.upgrades.filter { (search.isEmpty || $0.title.localizedStandardContains(search)) && !finding.contains($0.id) }
    }

    var body: some View {
        let (problems, going, finished) = sorted, (looking, stopped) = finding, waiting = waiting
        // What needs the person and what is moving first; titles waiting their turn, or for a copy
        // to turn up, after the downloads.
        let first = stopped + looking.filter(\.isWorking), later = looking.filter { !$0.isWorking }
        let found = first + later
        // Nothing at all on show: the page says so in its middle, not on the title's line alone.
        let isBare = store.list != nil && search.isEmpty && problems.isEmpty && going.isEmpty && finished.isEmpty
            && waiting.isEmpty && found.isEmpty && OnThisMac.isEmpty
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: Look.section) {
                    if store.list != nil { header(going, looking: looking, isBare: isBare) }
                    if !problems.isEmpty || !found.isEmpty || !going.isEmpty || !waiting.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            SectionHeader("On \(Helper.serverName)")
                            VStack(spacing: 0) {
                                // What needs the person, and what the selector is busy finding; the downloads; then
                                // titles waiting their turn or for a copy to turn up.
                                ForEach(Array(problems.enumerated()), id: \.element.hash) { index, download in
                                    row(download, first: index == 0, hovered: false)
                                }
                                ForEach(Array(first.enumerated()), id: \.element.id) { index, title in
                                    row(title, first: index == 0 && problems.isEmpty)
                                }
                                ForEach(Array(going.enumerated()), id: \.element.hash) { index, download in
                                    row(download, first: index == 0 && problems.isEmpty && first.isEmpty,
                                        hovered: Preview.number("hover") == problems.count + index + 1)
                                }
                                ForEach(Array(later.enumerated()), id: \.element.id) { index, title in
                                    row(title, first: index == 0 && problems.isEmpty && first.isEmpty && going.isEmpty)
                                }
                                if !waiting.isEmpty {
                                    WaitingRow(jobs: waiting).overlay(alignment: .top) {
                                        if !(problems + going).isEmpty || !found.isEmpty { RowDivider() }
                                    }
                                }
                            }
                        }
                    }
                    // Its cards scroll from edge to edge, as every shelf does.
                    OnThisMac().padding(.horizontal, -Look.page).id("on-this-mac")
                    if !finished.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                SectionHeader("Finished", count: finished.count)
                                Spacer()
                                if let days = store.settings?.clearFinishedDays, days > 0 {
                                    Text("Cleared \(days) days after they finish")
                                        .font(.system(size: 13))
                                        .foregroundStyle(.secondary)
                                        .help("Change this in Settings")
                                }
                                Button(showsFinished ? "Hide" : "Show") {
                                    withAnimation(reduceMotion ? nil : Motion.layout) { showsFinished.toggle() }
                                    UserDefaults.standard.set(showsFinished, forKey: "showsFinished")
                                }
                                .buttonStyle(QuietLink())
                            }
                            if showsFinished { finishedList(finished) }
                        }
                    }
                }
                .padding([.horizontal, .bottom], Look.page)
                .padding(.top, Look.page / 2)
                .frame(maxWidth: .infinity, minHeight: height, alignment: .topLeading)
                .id("page")
                // Not while searching: nothing moves in answer to a key press.
                .animation(search.isEmpty && !reduceMotion ? Motion.layout : nil, value: (problems + going).map(\.hash) + found.map(\.id))
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .task {
                // tests/screens.py: "scroll:end" shows the foot of the page.
                guard Preview.word("scroll") == "end" else { return }
                // The page's own foot, under its margin; again once a download's lines have come, which make On This
                // Mac taller.
                for wait in [5, 4] {
                    try? await Task.sleep(for: .seconds(wait))
                    withAnimation { proxy.scrollTo("page", anchor: .bottom) }
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) { StatusBanner(showsListAge: true) }
        .overlay {
            if store.list == nil, OnThisMac.isEmpty {
                Placeholder(isLoading: true, failure: store.failure)
            } else if !search.isEmpty, problems.isEmpty, going.isEmpty, finished.isEmpty, waiting.isEmpty, found.isEmpty {
                ContentUnavailableView.search(text: search)
            } else if isBare {
                NothingDownloading { store.section = .requests } openBooks: { store.section = .books }
            }
        }
        .findable($search, prompt: "Search downloads")
        .confirmationDialog(removing?.removalQuestion ?? "", item: $removing) { download in
            Button("Remove from Downloads", role: .destructive) { send("remove", [download]) }
        } message: { download in
            Text(download.removalMessage)
        }
        .confirmationDialog(replacing?.findAnotherQuestion ?? "", item: $replacing) { download in
            Button("Find Another Copy", role: .destructive) { Task { await store.change("searchAgain", ["hash": download.hash]) } }
        } message: { download in
            Text(download.findAnotherMessage(nil))
        }
        .deletes($deleting)
        .sheet(item: $details) { shown in
            // As the list has it now, so it follows a refresh, and closes once the list no longer has it.
            let listed = store.list?.downloads.first { $0.hash == shown.hash }
            DownloadDetails(download: listed ?? shown, isListed: store.list == nil || listed != nil, windowHeight: height)
        }
        .whileOnShow(id: store.reloads) { await requests.load(for: [store.reloads], unlessReadIn: 30) }
        .onChange(of: store.toShow, initial: true) { showWanted() }
        .onChange(of: store.list == nil) {
            showWanted()
            // tests/screens.py: "select:2" opens the second download's details, as Show Details does; "delete:ask" asks
            // to delete the first, as Delete… does, and "delete:yes" deletes it.
            let (problems, going, finished) = sorted
            let all = problems + going + finished
            if let n = Preview.number("select"), all.indices.contains(n - 1) { details = all[n - 1] }
            if Preview.word("delete") != nil, let first = all.first { deleting = .download(hash: first.hash) }
        }
    }

    /// The details of the download that Home or a clicked notification leads to, once there is a list to find it in.
    private func showWanted() {
        guard let hash = store.toShow, let list = store.list else { return }
        store.toShow = nil
        if let wanted = list.downloads.first(where: { $0.hash == hash }) { details = wanted }
    }

    /// The title, how many are downloading and about when they will all be done, how many the selector is finding a
    /// copy of, what is coming to this Mac, and Pause All or Resume All for the ones on show. Downloads that are complete
    /// are left alone: the finish rule would stop or share them again. "Nothing downloading" only when nothing is, and
    /// nothing under it, when the page's middle says so instead.
    private func header(_ going: [Download], looking: [Finding], isBare: Bool) -> some View {
        let unfinished = going.filter(\.isUnfinished)
        let running = unfinished.filter { !$0.paused }, stopped = unfinished.filter(\.paused)
        let here = Downloaded.shared.waiting.count
        var parts: [String] = []
        if !running.isEmpty {
            parts.append("\(running.count) downloading")
            if let longest = running.map(\.secondsLeft).max(), longest > 0 {
                parts.append("done in about " + runtime(max(Int(longest / 60), 1)))
            }
        }
        if !looking.isEmpty { parts.append("\(looking.count) finding a copy") }
        if here > 0 { parts.append("\(here) coming to this Mac") }
        if !stopped.isEmpty { parts.append("\(stopped.count) paused") }
        return VStack(alignment: .leading, spacing: 6) {
            Text("Downloads").font(.system(size: 30, weight: .bold)).accessibilityAddTraits(.isHeader)
            HStack(alignment: .firstTextBaseline) {
                Text(!parts.isEmpty ? parts.joined(separator: " · ") : isBare ? " " : ServerParts.shared.has("vpn") ? "Nothing downloading" : ServerParts.shared.cannotDownload)
                    .font(.system(size: 15))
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
    }

    private func allButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.system(size: 15, weight: .medium)).contentShape(.rect)
        }
        .buttonStyle(Pressable())
        .disabled(store.isChanging)
    }

    private func row(_ download: Download, first: Bool, hovered: Bool) -> some View {
        ServerRow(download: download, picture: store.pictures[download.hash], isBusy: store.isChanging, startsHovered: hovered,
                  toggle: { send(download.paused ? "resume" : "pause", [download]) },
                  remove: { remove(download) },
                  findAnother: { replacing = download },
                  open: { details = download })
            .overlay(alignment: .top) { if !first { RowDivider() } }
            .contextMenu { actions(for: download) }
            .id(download.hash)
    }

    /// A title the selector is finding a copy of, which opens its page, as Home's do.
    private func row(_ title: Finding, first: Bool) -> some View {
        FindingRow(finding: title, open: title.listed.map { listed in { store.pages.append(TitleLink.title(listed)) } })
            .overlay(alignment: .top) { if !first { RowDivider() } }
    }

    /// The finished downloads with a column each for what it is, its size, when it finished and where it is. A column's
    /// title sorts by it, and again the other way. A click opens the details, Remove shows under the pointer, and the rest
    /// is in the right-click menu, as on every row.
    private func finishedList(_ finished: [Download]) -> some View {
        let shown = Download.sorted(finished, by: finishedOrder.column, reversed: finishedOrder.reversed)
        return VStack(spacing: 0) {
            FinishedHeader(order: $finishedOrder)
            ForEach(Array(shown.enumerated()), id: \.element.hash) { index, download in
                FinishedRow(download: download, picture: store.pictures[download.hash], isStriped: index % 2 == 1,
                            isBusy: store.isChanging, startsHovered: Preview.number("finishedHover") == index + 1,
                            remove: { remove(download) }, open: { details = download })
                    .contextMenu { actions(for: download) }
                    .id(download.hash)
            }
        }
    }

    // MARK: Actions

    @ViewBuilder private func actions(for download: Download) -> some View {
        // Resume leaves a finished download alone, as Resume All does: it would start sharing it again.
        Group {
            if !download.paused {
                Button("Pause", systemImage: "pause.fill") { send("pause", [download]) }
            } else if !download.isComplete {
                Button("Resume", systemImage: "play.fill") { send("resume", [download]) }
            }
            if download.queuePosition > 0 {
                Divider()
                Button("Move to Top of Queue") { send("move", [download], ["to": "top"]) }
                Button("Move to Bottom of Queue") { send("move", [download], ["to": "bottom"]) }
            }
            Divider()
            Button("Show Details", systemImage: "info.circle") { details = download }
            Divider()
            Button(download.removeTitle, systemImage: "minus.circle") { remove(download) }
            Button("Delete…", systemImage: "trash", role: .destructive) { deleting = .download(hash: download.hash) }
        }
        .disabled(store.isChanging)
    }

    private func send(_ action: String, _ downloads: [Download], _ more: [String: Any] = [:]) {
        guard !downloads.isEmpty else { return }
        Task { await store.change(action, more.merging(["hashes": downloads.map(\.hash)]) { $1 }) }
    }

    /// A finished one at once, and any other once the person has said so.
    private func remove(_ download: Download) {
        guard !store.isChanging else { return }
        if download.asksToRemove { removing = download } else { send("remove", [download]) }
    }
}

/// A download on the server: its picture, its name, what it is, a thin bar and how far along, as one button that opens
/// its details. Pause and remove show beside it under the pointer; a failed one says why in amber, with Find Another
/// Copy there. The keyboard and VoiceOver, which have no pointer, reach pause and remove as the row's own actions.
private struct ServerRow: View {
    let download: Download
    let picture: String?
    let isBusy: Bool
    let toggle, remove, findAnother, open: () -> Void
    @State private var isHovered: Bool

    init(download: Download, picture: String?, isBusy: Bool, startsHovered: Bool, toggle: @escaping () -> Void,
         remove: @escaping () -> Void, findAnother: @escaping () -> Void, open: @escaping () -> Void) {
        (self.download, self.picture, self.isBusy) = (download, picture, isBusy)
        (self.toggle, self.remove, self.findAnother, self.open) = (toggle, remove, findAnother, open)
        _isHovered = State(initialValue: startsHovered)
    }

    private var isProblem: Bool { download.group == .problem }

    /// What it is; once it has the whole file, where it is; why it failed.
    private var line: String {
        if isProblem { return download.problemWords }
        return download.isComplete ? [download.detail, fileSize(download.size)].joined(separator: " · ") : download.facts
    }

    var body: some View {
        HStack(spacing: 18) {
            Button(action: open) {
                HStack(spacing: 16) {
                    Thumbnail(picture: picture, title: download.title, symbol: download.symbol)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(download.shortTitle).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                        Text(line)
                            .font(.system(size: 13))
                            .foregroundStyle(isProblem ? AnyShapeStyle(Look.amber) : AnyShapeStyle(.secondary))
                            .lineLimit(1)
                            .monospacedDigit()
                        if !download.isComplete, !isProblem {
                            ThinBar(value: max(download.progress, 0.01), isMoving: download.isMoving)
                                .frame(maxWidth: 560)
                                .padding(.top, 9)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if !download.isComplete, !isProblem {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(download.percent).font(.system(size: 15, weight: .semibold))
                            Text(download.left).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .monospacedDigit()
                    }
                }
                .padding(.vertical, 10)
                .frame(minHeight: 74)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(isProblem ? ([download.name] + download.reasons).joined(separator: "\n") : download.name)
            .accessibilityHint("Shows its details")
            .accessibilityActions {
                if !download.isComplete, !isProblem { Button(download.paused ? "Resume" : "Pause", action: toggle) }
                Button(download.removeTitle, action: remove)
            }
            beside
        }
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(.primary.opacity(isHovered ? 0.05 : 0))
                .padding(.horizontal, -12)
        }
        .contentShape(.rect)
        .onHover { isHovered = $0 }
        .animation(Motion.hover, value: isHovered)
    }

    @ViewBuilder private var beside: some View {
        if isProblem {
            if download.isMovieOrShow {
                Button("Find Another Copy…", action: findAnother)
                    .buttonStyle(GlassButton(height: 32))
                    .fixedSize()
                    .disabled(isBusy)
                    .help("Drop this download, never take this copy again, and look for another")
            }
        } else if isHovered {
            HStack(spacing: 10) {
                if !download.isComplete {
                    round(download.paused ? "Resume" : "Pause", symbol: download.paused ? "play.fill" : "pause.fill", action: toggle)
                }
                round(download.removeTitle, symbol: "xmark", action: remove)
            }
            .disabled(isBusy)
            .transition(.opacity)
        }
    }

    private func round(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonStyle(GlassButton(round: true, height: 32))
            .help(title)
            .accessibilityLabel(title)
    }
}

/// The Finished list's columns: the name takes the room the others leave. Shared by its titles and its rows.
private enum FinishedColumns {
    static let kind: CGFloat = 92, size: CGFloat = 84, finished: CGFloat = 112, status: CGFloat = 128
    /// The small picture before a name, and Remove's place at the end, kept whether it shows or not.
    static let picture: CGFloat = 44, remove: CGFloat = 24, gap: CGFloat = 16

    static func width(_ column: Download.Column) -> CGFloat? {
        switch column {
        case .name: nil
        case .kind: kind
        case .size: size
        case .finished: finished
        case .status: status
        }
    }

    /// Sizes line up on their right edge, as numbers do in a list.
    static func alignment(_ column: Download.Column) -> Alignment { column == .size ? .trailing : .leading }
}

/// The columns' titles, as a list view has them: each one sorts by its column, and again the other way, and the one in
/// use has an arrow.
private struct FinishedHeader: View {
    @Binding var order: (column: Download.Column, reversed: Bool)

    var body: some View {
        HStack(spacing: FinishedColumns.gap) {
            ForEach(Download.Column.allCases, id: \.self) { title($0) }
            Color.clear.frame(width: FinishedColumns.remove, height: 1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .overlay(alignment: .bottom) { Divider() }
    }

    @ViewBuilder private func title(_ column: Download.Column) -> some View {
        let button = Button {
            order = order.column == column ? (column, !order.reversed) : (column, false)
        } label: {
            HStack(spacing: 4) {
                Text(column.rawValue)
                if order.column == column {
                    Image(systemName: order.reversed ? "chevron.up" : "chevron.down").font(.system(size: 9, weight: .bold))
                }
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(order.column == column ? .primary : .secondary)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Sort by \(column.rawValue)")
        if let width = FinishedColumns.width(column) {
            button.frame(width: width, alignment: FinishedColumns.alignment(column))
        } else {
            button.padding(.leading, FinishedColumns.picture + 12).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A finished download on one line: a small picture and the name, what it is, its size, when it finished and where it
/// is ("In your library", "Sharing"), as one button that opens its details. Every other row is shaded, as a list view's
/// are.
private struct FinishedRow: View {
    let download: Download
    let picture: String?
    let isStriped: Bool
    let isBusy: Bool
    let remove, open: () -> Void
    @State private var isHovered: Bool

    init(download: Download, picture: String?, isStriped: Bool, isBusy: Bool, startsHovered: Bool,
         remove: @escaping () -> Void, open: @escaping () -> Void) {
        (self.download, self.picture, self.isStriped, self.isBusy, self.remove, self.open) =
            (download, picture, isStriped, isBusy, remove, open)
        _isHovered = State(initialValue: startsHovered)
    }

    var body: some View {
        HStack(spacing: FinishedColumns.gap) {
            Button(action: open) {
                HStack(spacing: FinishedColumns.gap) {
                    HStack(spacing: 12) {
                        Thumbnail(picture: picture, title: download.title, symbol: download.symbol, width: FinishedColumns.picture)
                        Text(download.title).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    cell(download.kindName, .kind)
                    cell(fileSize(download.size), .size)
                    cell(download.finishedAt.formatted(.dateTime.month(.abbreviated).day().year()), .finished)
                    cell(download.detail, .status)
                }
                .padding(.leading, 8)
                .frame(height: 38)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(download.name)
            .accessibilityHint("Shows its details")
            .accessibilityAction(named: download.removeTitle, remove)
            ZStack {
                if isHovered {
                    Button(action: remove) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 15))
                            .foregroundStyle(.secondary)
                            .frame(width: FinishedColumns.remove, height: 38)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusy)
                    .help(download.removeTitle)
                    .accessibilityLabel(download.removeTitle)
                    .transition(.opacity)
                }
            }
            .frame(width: FinishedColumns.remove)
        }
        .padding(.trailing, 8)
        .background {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(.primary.opacity(isHovered ? 0.07 : isStriped ? 0.035 : 0))
        }
        .contentShape(.rect)
        .onHover { isHovered = $0 }
        .animation(Motion.hover, value: isHovered)
    }

    private func cell(_ words: String, _ column: Download.Column) -> some View {
        Text(words)
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .monospacedDigit()
            .frame(width: FinishedColumns.width(column), alignment: FinishedColumns.alignment(column))
    }
}

/// A title the selector is finding a copy of, before it is a download: its picture, its name, the episodes, and what
/// the selector is doing: "Trying 3 copies · 12 MB/s", "Waiting its turn". It works on one title at a time, and tries
/// each one's copies for a few minutes to pick the best; a small spinner shows while it works on this one. One it
/// stopped looking for says so in amber, with the selector's reason. It opens the title's page, unless the selector
/// couldn't say which title it is.
private struct FindingRow: View {
    let finding: Finding
    let open: (() -> Void)?
    @State private var isHovered = false

    var body: some View {
        Group {
            if let open {
                Button(action: open) { row }.buttonStyle(.plain)
            } else {
                row.accessibilityElement(children: .combine)
            }
        }
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(.primary.opacity(isHovered && open != nil ? 0.05 : 0))
                .padding(.horizontal, -12)
        }
        .onHover { isHovered = $0 }
        .animation(Motion.hover, value: isHovered)
        .help([finding.title, finding.facts, finding.words, finding.reason].filter { !$0.isEmpty }.joined(separator: "\n"))
    }

    private var row: some View {
        HStack(spacing: 16) {
            Thumbnail(picture: finding.picture, title: finding.title, symbol: finding.symbol)
            VStack(alignment: .leading, spacing: 3) {
                Text(finding.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                if !finding.facts.isEmpty {
                    Text(finding.facts).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1)
                }
                Text(finding.isStopped && !finding.reason.isEmpty ? "Stopped looking: " + finding.reason : finding.words)
                    .font(.system(size: 13))
                    .foregroundStyle(finding.isStopped ? AnyShapeStyle(Look.amber) : AnyShapeStyle(.secondary))
                    .lineLimit(1)
                    .monospacedDigit()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if finding.isWorking {
                ProgressView().controlSize(.small).accessibilityHidden(true)
            }
        }
        .padding(.vertical, 10)
        .frame(minHeight: 74)
        .contentShape(.rect)
    }
}

/// The movies in the library whose 4K copy the selector is still looking for, as one row: their names say which, and
/// each one's reason is in the tooltip. Discover's Your Requests lists them one by one.
private struct WaitingRow: View {
    let jobs: [RequestList.Looking]

    var body: some View {
        let names = jobs.prefix(3).map(\.title).joined(separator: ", ") + (jobs.count > 3 ? " and \(jobs.count - 3) more" : "")
        HStack(spacing: 16) {
            Thumbnail(picture: jobs[0].picture, title: jobs[0].title, symbol: jobs[0].symbol)
            VStack(alignment: .leading, spacing: 3) {
                Text(jobs.count == 1 ? jobs[0].title : "\(jobs.count) movies").font(.system(size: 15, weight: .semibold)).lineLimit(1)
                Text(jobs.count == 1 ? "Waiting for a 4K copy" : "Waiting for a 4K copy: " + names)
                    .font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 10)
        .frame(minHeight: 74)
        .contentShape(.rect)
        .help(jobs.map { [$0.title, $0.reason].joined(separator: ": ") }.joined(separator: "\n"))
    }
}

/// Between rows, from where their words start.
private struct RowDivider: View {
    var body: some View { Divider().padding(.leading, Thumbnail.width + 16) }
}

/// A download's poster whole on a blurred copy of itself, at 16:9: grey, with its symbol, until there is a poster.
struct Thumbnail: View {
    static let width: CGFloat = 96
    let picture: String?
    let title, symbol: String
    var width = Self.width

    var body: some View {
        let loaded = picture.flatMap { Pictures.shared[$0] } != nil
        Rectangle().fill(.quaternary)
            .overlay {
                // Blurred only once it has loaded: a blurred grey comes out white or black.
                if loaded { WideImage(id: picture).blur(radius: width / 8, opaque: true).transition(.opacity) }
            }
            .overlay { Picture(id: picture, title: title, symbol: symbol, width: width * 0.36) }
            .frame(width: width, height: width * 9 / 16)
            .clipShape(.rect(cornerRadius: width / 12, style: .continuous))
            .animation(Motion.appear, value: loaded)
    }
}

/// The limit on every download together. Choosing one keeps the upload limit as it is.
struct SpeedLimitPicker: View {
    private static let choices = [1, 2, 5, 10, 25].map { $0 * 1_000_000 }
    @Environment(Store.self) private var store

    var body: some View {
        let limit = store.settings?.downloadLimit ?? 0
        Picker("Speed Limit", selection: Binding(get: { limit }, set: { new in Task { await store.setDownloadLimit(new) } })) {
            Text("Unlimited").tag(0)
            ForEach(Set(Self.choices + [limit]).subtracting([0]).sorted(), id: \.self) { Text(speed($0)).tag($0) }
        }
    }
}

/// A section's title, as a grouped form draws one. The form draws the title of a section that follows one with no rows
/// (the details' poster, when there are no warnings under it) small and gray instead.
private struct SectionTitle: View {
    let title: String
    init(_ title: String) { self.title = title }
    var body: some View { Text(title).font(.headline).foregroundStyle(.primary) }
}

/// One download's details, in a sheet: from a click on its row, or Show Details in its menu. How it is going, with Pause or Resume; its place in the queue; its own speed limits; its files, each
/// of which can be left out; what is known about it: its peers and how much of the file they have, its trackers, what
/// Radarr or Sonarr downloaded it as, the release's name; and Look for More Peers, Find Another Copy, Remove and Delete.
/// Its details are read every 3 seconds while it is open, and it closes once the list no longer has the download.
struct DownloadDetails: View {
    let download: Download
    /// Whether the list still has it: Remove, Find Another Copy and Delete take it away.
    var isListed = true
    /// The main window's height: the sheet keeps within it.
    var windowHeight: CGFloat = 800
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var info: DownloadInfo?
    @State private var files: [TorrentFiles.File]?
    @State private var filesFailure: String?
    /// What is typed, until it is applied. Nil shows the limit in use, which qBittorrent may have rounded.
    @State private var typedDownload: Int?
    @State private var typedUpload: Int?
    @State private var askingToRemove = false
    @State private var askingToFindAnother = false
    @State private var deleting: Deletable?
    /// When Look for More Peers last asked: it says so for half a minute after.
    @State private var askedForPeers: Date?

    private var picture: String? { store.pictures[download.hash] }

    var body: some View {
        Form {
            Section {
                ForEach(download.reasons, id: \.self) {
                    Label($0, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Look.amber).textSelection(.enabled)
                }
                if let note = download.note { LesserNote(text: note) }
            } header: {
                header
            }
            if download.isUnfinished {
                now
                if download.queuePosition > 0 { queue }
            } else if download.group != .problem {
                sharing
            }
            // Limits do nothing once a download has finished and stopped.
            if !(download.isComplete && download.paused) {
                Section("Speed Limits") {
                    Group {
                        LimitField(title: "Download", bytes: Binding(get: { wantedLimits.0 }, set: { typedDownload = $0 }))
                        LimitField(title: "Upload", bytes: Binding(get: { wantedLimits.1 }, set: { typedUpload = $0 }))
                    }
                    .onSubmit(applyLimits)     // Return in a field applies it.
                    if limitsAreChanged { Button("Apply", action: applyLimits).disabled(store.isChanging) }
                }
            }
            fileList
            information
            Section {
                HStack(spacing: 10) {
                    if canLookForPeers {
                        let asked = askedForPeers.map { $0.timeIntervalSinceNow > -30 } ?? false
                        Button(asked ? "Asked for Peers" : "Look for More Peers", systemImage: asked ? "checkmark" : "antenna.radiowaves.left.and.right") {
                            Task { if await store.change("reannounce", ["hashes": [download.hash]]) { askedForPeers = .now } }
                        }
                        .disabled(asked)
                        .fixedSize()
                        .help("Ask its trackers for more peers now")
                    }
                    if download.isMovieOrShow, download.group != .problem, canFindAnother {
                        Button("Find Another Copy…", systemImage: "arrow.triangle.2.circlepath") { askingToFindAnother = true }
                            .fixedSize()
                            .help("Drop this download, never take this copy again, and look for another")
                    }
                    Spacer(minLength: 0)
                    Menu("More") {
                        Button(download.removeTitle) { if download.asksToRemove { askingToRemove = true } else { remove() } }
                        Button("Delete…", role: .destructive) { deleting = .download(hash: download.hash) }
                    }
                    .fixedSize()
                }
                .labelStyle(.titleOnly)
                .buttonStyle(.bordered)
                .disabled(store.isChanging)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .animation(Motion.appear, value: Pictures.shared[picture ?? ""] != nil)
        // As tall as the window it is over allows, scrolling inside.
        .frame(minWidth: 480, idealWidth: 540, minHeight: 300, idealHeight: min(680, windowHeight - 80))
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
        .confirmationDialog(download.removalQuestion, isPresented: $askingToRemove) {
            Button("Remove from Downloads", role: .destructive, action: remove)
        } message: {
            Text(download.removalMessage)
        }
        .confirmationDialog(download.findAnotherQuestion, isPresented: $askingToFindAnother) {
            Button("Find Another Copy", role: .destructive) { Task { await store.change("searchAgain", ["hash": download.hash]) } }
        } message: {
            Text(download.findAnotherMessage(info))
        }
        .deletes($deleting)
        .onChange(of: isListed) { if !isListed { dismiss() } }
        .task(id: download.hash) {
            while !Task.isCancelled {
                await readDetails()
                try? await Task.sleep(for: .seconds(3))
            }
        }
        .task { if store.settings == nil { await store.readSettings() } }     // How many download at once, under the queue.
    }

    /// The poster on the backdrop, the name, how it is going, a progress bar, and Pause or Resume. A failed one has Find
    /// Another Copy instead.
    private var header: some View {
        // A header has no box around it, so the poster sits on the backdrop, which scrolls with it.
        VStack(spacing: 10) {
            Picture(id: picture, title: download.title, symbol: download.symbol, width: 110)
                .shadow(color: .black.opacity(0.3), radius: 14, y: 8)
                .padding(.top, 8)
            Text(download.shortTitle).font(.title3.bold()).multilineTextAlignment(.center).textSelection(.enabled)
            let facts = [download.year, download.facts].filter { !$0.isEmpty }.joined(separator: " · ")
            if !facts.isEmpty { Text(facts).foregroundStyle(Look.onBackdrop) }
            if download.isUnfinished {
                VStack(spacing: 6) {
                    ProgressView(value: min(max(download.progress, 0), 1)).tint(download.isMoving ? .accentColor : .secondary)
                    HStack {
                        Text(download.amount)
                        Spacer()
                        Text(download.left)
                    }
                    .foregroundStyle(Look.onBackdrop)
                    .monospacedDigit()
                }
                .padding(.horizontal, 40)
                .padding(.top, 4)
                Button(download.paused ? "Resume" : "Pause", systemImage: download.paused ? "play.fill" : "pause.fill") {
                    Task { await store.change(download.paused ? "resume" : "pause", ["hashes": [download.hash]]) }
                }
                .buttonStyle(GlassButton(height: 34))
                .disabled(store.isChanging)
                .padding(.top, 4)
            } else if download.group == .problem {
                if download.isMovieOrShow, canFindAnother {
                    Button("Find Another Copy…", systemImage: "arrow.triangle.2.circlepath") { askingToFindAnother = true }
                        .buttonStyle(GlassButton(height: 34))
                        .disabled(store.isChanging)
                        .padding(.top, 4)
                }
            } else {
                Text(download.status).foregroundStyle(Look.onBackdrop).monospacedDigit()
            }
        }
        .frame(maxWidth: .infinity)
        .font(.body)     // A header's own text is small and gray.
        .foregroundStyle(.primary)
        .padding(.bottom, 8)
        .background(alignment: .top) { Backdrop(picture: picture).frame(height: 300).padding(.horizontal, -40).padding(.top, -60) }
    }

    private var now: some View {
        Section {
            LabeledContent("Speed", value: download.isMoving ? speed(download.downloadSpeed) : download.paused ? "Paused" : download.detail)
            if let average = info?.averageSpeed, average > 0 { LabeledContent("Average Speed", value: speed(average)) }
            if download.uploadSpeed > 0 { LabeledContent("Sharing At", value: speed(download.uploadSpeed)) }
            LabeledContent("Connected To", value: download.connected(info))
            if let words = info?.availabilityWords {
                LabeledContent("Availability") {
                    Text(words)
                    if info?.isIncomplete == true {
                        Text("Nobody it can reach has the whole file").foregroundStyle(Look.amber)
                    }
                }
            }
            if let info, info.isIncomplete, info.lastSeenComplete > 0 {
                LabeledContent("Last Seen Whole") {
                    Text(Date(timeIntervalSince1970: TimeInterval(info.lastSeenComplete)), format: .relative(presentation: .named))
                }
            }
            if let info { LabeledContent("Downloading For", value: info.elapsedWords) }
        } header: {
            SectionTitle("Now")
        }
        .monospacedDigit()
    }

    private var sharing: some View {
        Section {
            if download.uploadSpeed > 0 { LabeledContent("Sharing At", value: speed(download.uploadSpeed)) }
            if let info, info.uploaded > 0 { LabeledContent("Uploaded", value: fileSize(info.uploaded)) }
            LabeledContent("Ratio", value: download.ratio.formatted(.number.precision(.fractionLength(2))))
            if download.group == .finished {
                LabeledContent("Finished", value: download.finishedAt.formatted(date: .abbreviated, time: .shortened))
            }
        } header: {
            SectionTitle("Sharing")
        }
        .monospacedDigit()
    }

    /// Its place in qBittorrent's queue, which downloads a few at a time, with four buttons to move it.
    private var queue: some View {
        let count = max((store.list?.downloads ?? []).map(\.queuePosition).max() ?? 0, download.queuePosition)
        // Up and down came with Dec 9's helper, as did its details.
        let moves = info == nil ? [QueueMove.top, .bottom] : QueueMove.allCases
        return Section {
            LabeledContent("Place in Queue") {
                HStack(spacing: 12) {
                    Text("\(download.queuePosition) of \(count)").monospacedDigit()
                    ControlGroup {
                        ForEach(moves, id: \.self) { move in
                            Button(move.name, systemImage: move.symbol) {
                                Task { await store.change("move", ["hashes": [download.hash], "to": move.rawValue]) }
                            }
                            .disabled(!move.moves(from: download.queuePosition, of: count))
                            .help(move.name)
                        }
                    }
                    .labelStyle(.iconOnly)
                    .fixedSize()
                    .disabled(store.isChanging)
                }
            }
        } header: {
            Text("Queue")
        } footer: {
            if let active = store.settings?.activeDownloads {
                Text("\(Helper.serverName) downloads \(active) at a time. The rest wait their turn in this order.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var fileList: some View {
        Section(files.map { $0.count == 1 ? "File" : "\($0.count) Files" } ?? "Files") {
            if let files {
                ForEach(files) { file in
                    let state = file.progress >= 1 ? "Downloaded" : !file.wanted ? "Skipped" : percentDone(file.progress)
                    if files.count > 1, file.wanted, file.progress >= 1 {
                        // It's here, so it can't be skipped any more: no box to tick, which would gray its words out.
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(file.shortName).help(file.name)
                                Text(fileSize(file.size) + (download.isComplete ? "" : " · " + state))
                                    .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                            }
                        } icon: {
                            Image(systemName: "doc").foregroundStyle(.secondary)
                        }
                    } else if files.count > 1 {
                        Toggle(isOn: Binding(get: { file.wanted }, set: { choose(file, $0) })) {
                            Text(file.shortName).help(file.name)
                            Text(fileSize(file.size) + " · " + state).monospacedDigit()
                        }
                        .toggleStyle(.checkbox)
                        .disabled(store.isChanging)
                    } else {
                        LabeledContent {
                            Text(fileSize(file.size)).monospacedDigit()
                        } label: {
                            Text(file.shortName).help(file.name)
                        }
                    }
                }
            } else if let filesFailure {
                Text(filesFailure).foregroundStyle(.secondary)
            } else {
                ProgressView().controlSize(.small)
            }
        }
    }

    private var information: some View {
        Section("Information") {
            if let found = info?.foundBy { LabeledContent("Found By", value: found) }
            if let quality = info?.quality { LabeledContent("Quality", value: quality) }
            if let formats = info?.formats, !formats.isEmpty { LabeledContent("Formats", value: formats.joined(separator: ", ")) }
            if let languages = info?.languages, !languages.isEmpty {
                LabeledContent(languages.count == 1 ? "Language" : "Languages", value: languages.joined(separator: ", "))
            }
            if let trackers = info?.trackerWords { LabeledContent("Trackers", value: trackers) }
            LabeledContent("Added") {
                Text(Date(timeIntervalSince1970: TimeInterval(download.added)), format: .dateTime.month().day().year().hour().minute())
            }
            LabeledContent("Release") {
                Text(download.name).foregroundStyle(.secondary).textSelection(.enabled).multilineTextAlignment(.trailing)
            }
        }
    }

    /// The sheet closes once the list no longer has it.
    private func remove() { Task { await store.change("remove", ["hashes": [download.hash]]) } }

    private var canLookForPeers: Bool { download.isUnfinished && !download.paused && info != nil }
    /// Radarr or Sonarr still lists it. Before its details have come, only a failed one is offered, as its row offers it.
    private var canFindAnother: Bool { info?.canFindAnother ?? (download.group == .problem) }

    private var wantedLimits: (Int, Int) { (typedDownload ?? download.downloadLimit, typedUpload ?? download.uploadLimit) }
    private var limitsAreChanged: Bool { wantedLimits != (download.downloadLimit, download.uploadLimit) }

    /// Reads what is typed when it runs, not when the sheet was last drawn.
    private func applyLimits() {
        let (down, up) = wantedLimits
        guard limitsAreChanged, !store.isChanging else { return }
        Task {
            if await store.change("limitDownload", ["hash": download.hash, "download": down, "upload": up]) {
                (typedDownload, typedUpload) = (nil, nil)
            }
        }
    }

    private func readDetails() async {
        do {
            let read: DownloadInfo = try await Helper.call("downloadInfo", ["hash": download.hash])
            (info, files, filesFailure) = (read, read.files, nil)
        } catch where !(error is CancellationError) {
            // A helper before Dec 9 has no details: its files alone, as before.
            guard info == nil else { return }
            do {
                let reply: TorrentFiles = try await Helper.call("files", ["hash": download.hash])
                (files, filesFailure) = (reply.files, nil)
            } catch where !(error is CancellationError) {
                if files == nil { filesFailure = error.localizedDescription }
            } catch {}
        } catch {}
    }

    private func choose(_ file: TorrentFiles.File, _ wanted: Bool) {
        Task {
            await store.change("chooseFiles", ["hash": download.hash, "indexes": [file.index], "wanted": wanted])
            await readDetails()
        }
    }
}
