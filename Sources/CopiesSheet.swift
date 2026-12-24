import SwiftUI

/// Which of a request's jobs Choose a Copy is for: a movie's, or a show's season.
struct CopyChoice: Identifiable {
    let season: Int?
    var id: Int { season ?? -1 }
}

/// Choose a Copy, for a title still being looked for: every copy Radarr or Sonarr found, with what turned each down, to
/// download whatever turned it down; above them, Allow Once, which lets some of those rules go for this title alone,
/// so the selector looks again with them until a copy starts downloading. Opened from a request page's Why It Isn't
/// Here Yet. A copy that was turned down asks first. As the iPhone's and iPad's CopiesSheet.
struct CopiesSheet: View {
    let type: String
    let tmdb: Int
    let name: String
    let season: Int?
    @Environment(\.dismiss) private var dismiss
    @State private var list: CopyList?
    @State private var failure: String?
    /// The rules ticked under Allow Once.
    @State private var letting: Set<String> = []
    /// The rules let go now, once Allow Once has answered.
    @State private var allowedNow: Set<String>?
    @State private var selection: CopyList.Copy.ID?
    @State private var order = [KeyPathComparator(\CopyList.Copy.order)]
    @State private var message: String?
    @State private var sendFailure: String?
    @State private var isSending = false
    @State private var isDone = false
    @State private var confirming: CopyList.Copy?
    @State private var reads = 0

    private var fields: [String: Any] { CopyList.fields(type: type, tmdb: tmdb, season: season) }
    private var picked: CopyList.Copy? { list?.copies.first { $0.id == selection } }
    private var allowed: Set<String> { allowedNow ?? Set(list?.allowed ?? []) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Choose a Copy").font(.title.bold())
                Text(season.map { "\(name) · Season \($0)" } ?? name).font(.title3).foregroundStyle(.secondary).lineLimit(2)
            }
            .padding([.horizontal, .top], 24)
            .padding(.bottom, 16)

            if let list {
                if !list.note.isEmpty {
                    Label(list.note, systemImage: "info.circle")
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 24)
                        .padding(.bottom, 12)
                }
                if !list.rules.isEmpty, list.canAllow || !allowed.isEmpty { allowOnce(list).padding(.horizontal, 24).padding(.bottom, 16) }
            }

            // It gives way in a short window, as the sheet does in a narrow one, so Download stays in sight.
            copies
                .frame(height: min(max(MainWindow.shared.height - 380, 150), 300))
                .background(.background, in: .rect(cornerRadius: Look.cardRadius))
                .clipShape(.rect(cornerRadius: Look.cardRadius))
                .overlay { RoundedRectangle(cornerRadius: Look.cardRadius, style: .continuous).strokeBorder(.separator) }
                .padding(.horizontal, 24)

            HStack(spacing: 12) {
                if let line = sendFailure ?? message {
                    Outcome(line, isDone: sendFailure == nil)
                        .fontWeight(.medium)
                        .lineLimit(2)
                        .transition(.opacity)
                }
                Spacer()
                if isSending { ProgressView().controlSize(.small) }
                Button(isDone || message != nil ? "Done" : "Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isSending)
                if !isDone {
                    Button("Download") { download() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(picked == nil || list?.canChoose != true || isSending)
                }
            }
            .controlSize(.large)
            .padding(24)
            .animation(Motion.appear, value: message)
            .animation(Motion.appear, value: sendFailure)
        }
        .frame(width: min(MainWindow.shared.width - 48, 980))
        .interactiveDismissDisabled(isSending)
        .task(id: reads) { await load() }
        .confirmationDialog("Download a copy that was turned down?", isPresented: Binding(
            get: { confirming != nil }, set: { if !$0 { confirming = nil } }), presenting: confirming) { copy in
            Button("Download") { Task { await take(copy) } }
            Button("Cancel", role: .cancel) {}
        } message: { copy in
            Text(copy.turnedDown + ".")
        }
    }

    /// The rules that turned copies down, as checkboxes, and the button that lets the ticked ones go.
    private func allowOnce(_ list: CopyList) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                Text(list.selector ? "Let these go for this title alone. The selector looks again with them until a copy starts downloading."
                                   : "Download the best copy these let through. They’re let go for this title alone.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                LazyVGrid(columns: [GridItem(.flexible(), alignment: .topLeading), GridItem(.flexible(), alignment: .topLeading)],
                          alignment: .leading, spacing: 10) {
                    ForEach(list.rules) { rule in
                        Toggle(isOn: Binding(get: { letting.contains(rule.id) },
                                             set: { if $0 { letting.insert(rule.id) } else { letting.remove(rule.id) } })) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(rule.name)
                                Text(rule.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .toggleStyle(.checkbox)
                        .disabled(!list.canAllow || isSending || isDone)
                    }
                }
                HStack {
                    if !allowed.isEmpty {
                        Text("Allowed once now: " + allowed.sorted().map { CopyList.Rule.name(of: $0) }.formatted(.list(type: .and)))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(list.selector ? (letting.isEmpty && !allowed.isEmpty ? "Use the Usual Rules" : "Look Again With These") : "Download the Best Fit") {
                        Task { await allow() }
                    }
                    .disabled(!list.canAllow || isSending || isDone || (list.selector ? letting == allowed : letting.isEmpty))
                }
            }
            .padding(6)
        } label: {
            Text("Allow Once").font(.headline)
        }
    }

    @ViewBuilder private var copies: some View {
        if let list {
            if list.copies.isEmpty {
                ContentUnavailableView("No Copies Found", systemImage: "magnifyingglass",
                                       description: Text("\(list.app) found no copies on the indexers just now."))
            } else {
                Table(list.copies.sorted(using: order), selection: $selection, sortOrder: $order) {
                    TableColumn("Release", value: \.title) { Text($0.title).help($0.title) }.width(min: 200)
                    if type == "tv" {
                        TableColumn("Episodes", value: \.episodes) { Text($0.episodes) }.width(90)
                    }
                    TableColumn("Quality", value: \.quality) { Text($0.quality) }.width(96)
                    TableColumn("Size", value: \.size) { Text($0.sizeText).monospacedDigit() }.width(70)
                    TableColumn("Seeds", value: \.seeders) { Text($0.seeders, format: .number).monospacedDigit() }.width(50)
                    TableColumn("Source", value: \.indexer) { Text($0.indexer) }.width(min: 70, ideal: 90)
                    TableColumn("Turned Down For") { copy in
                        if copy.blocks.isEmpty {
                            Text("Nothing").foregroundStyle(.secondary)
                        } else {
                            Text(copy.turnedDown)
                                .foregroundStyle(copy.passes(letting: letting) && !letting.isEmpty ? .secondary : .primary)
                                .help(copy.turnedDown)
                        }
                    }
                    .width(min: 160, ideal: 280)
                }
                .alternatingRowBackgrounds(.disabled)
                .disabled(isSending || isDone)
            }
        } else if let failure {
            ContentUnavailableView {
                Label("Couldn’t Look for Copies", systemImage: "exclamationmark.triangle")
            } description: {
                Text(failure)
            } actions: {
                Button("Try Again") { reads += 1 }
            }
        } else {
            ProgressView("Looking for copies. This can take up to a minute.")
                .controlSize(.large)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func load() async {
        list = nil
        failure = nil
        do {
            let found: CopyList = try await Helper.call("copies", fields, timeout: 240)
            list = found
            letting = Set(found.allowed)
            allowedNow = nil
            // tests/screens.py: "bypass:allow" ticks the first two rules; "bypass:confirm" picks the first copy turned
            // down and presses Download, for its question.
            if Preview.word("bypass") == "allow" { letting.formUnion(found.rules.prefix(2).map(\.id)) }
            if Preview.word("bypass") == "confirm", let copy = found.copies.first(where: { !$0.blocks.isEmpty }) {
                selection = copy.id
                download()
            }
        } catch is CancellationError {
        } catch {
            failure = error.localizedDescription
        }
    }

    private func download() {
        guard let picked, !isSending else { return }
        if picked.blocks.isEmpty { Task { await take(picked) } } else { confirming = picked }
    }

    private func take(_ copy: CopyList.Copy) async {
        guard !isSending else { return }
        isSending = true
        (message, sendFailure) = (nil, nil)
        defer { isSending = false }
        do {
            let reply: CopyOutcome = try await Helper.call("takeCopy", fields.merging(["copy": copy.id]) { $1 }, timeout: 300)
            message = reply.message
            isDone = true
        } catch {
            sendFailure = changeProblem(error)
        }
        await RequestStore.shared.load()
    }

    private func allow() async {
        guard let list, !isSending else { return }
        isSending = true
        (message, sendFailure) = (nil, nil)
        defer { isSending = false }
        do {
            let reply: CopyOutcome = try await Helper.call("allowOnce", fields.merging(["allow": letting.sorted()]) { $1 }, timeout: 300)
            message = reply.message
            if list.selector { allowedNow = letting } else { isDone = true }
        } catch {
            sendFailure = changeProblem(error)
        }
        await RequestStore.shared.load()
    }
}
