import SwiftUI

/// Which of a request's jobs Choose a Copy is for: a movie's, or a show's season.
struct CopyChoice: Identifiable {
    let season: Int?
    var id: Int { season ?? -1 }
}

/// The selector's reasons, a season at a time, each with Choose a Copy: every copy found and what turned it down, to
/// download one anyway or let some rules go once. On the iPad's page for a request, and on a show's for its seasons still
/// to come.
struct WhyNotHere: View {
    let name: String
    let jobs: [RequestList.Looking]
    let choose: (CopyChoice) -> Void
    @Environment(Pad.self) private var pad: Pad?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(name).font(pad == nil ? .title3.bold() : .title2.bold()).accessibilityAddTraits(.isHeader)
            ForEach(jobs.sorted { ($0.season ?? 0) < ($1.season ?? 0) }) { job in
                VStack(alignment: .leading, spacing: 3) {
                    if let season = job.season {
                        Text("Season \(season) · " + episodeNames(job.episodes)).font(.subheadline.weight(.semibold))
                    }
                    Text(job.words).font(.subheadline).foregroundStyle(.secondary).textSelection(.enabled)
                    if let line = job.allowedLine { Text(line).font(.subheadline).foregroundStyle(.secondary) }
                    Button("Choose a Copy…") { choose(CopyChoice(season: job.season)) }
                        .buttonStyle(.bordered)
                        .padding(.top, 6)
                }
                .frame(maxWidth: 640, alignment: .leading)
            }
        }
        .pageMargins(pad: pad != nil)
    }
}

/// Choose a Copy, for a title still being looked for: every copy Radarr or Sonarr found, with what turned each down, to
/// download whatever turned it down. Over them, one row for Allow Once, whose page lets some of those rules go for this
/// title alone, so the selector looks again with them until a copy starts downloading. Opened from a request's Why It
/// Isn't Here Yet: a sheet over the iPhone's request, a page-sized one on the iPad. A copy that was turned down asks
/// first. As the Mac's CopiesSheet, which has room for the rules and the copies at once.
struct CopiesSheet: View {
    private enum Page { case allowOnce }

    let type: String
    let tmdb: Int
    let name: String
    let season: Int?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var size
    @State private var path: [Page] = []
    @State private var list: CopyList?
    @State private var failure: String?
    /// The rules ticked on Allow Once's page.
    @State private var letting: Set<String> = []
    /// The rules let go now, once Allow Once has answered.
    @State private var allowedNow: Set<String>?
    @State private var selection: CopyList.Copy.ID?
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
        NavigationStack(path: $path) {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(name).font(.headline).lineLimit(3)
                        if let season { Text("Season \(season)").font(.subheadline).foregroundStyle(.secondary) }
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                } footer: {
                    if let note = list?.note, !note.isEmpty { Label(note, systemImage: "info.circle") }
                }
                if let list, !list.rules.isEmpty, list.canAllow || !allowed.isEmpty {
                    Section {
                        NavigationLink(value: Page.allowOnce) {
                            LabeledContent("Allow Once", value: allowed.count > 1 ? "\(allowed.count) Rules"
                                           : allowed.first.map { CopyList.Rule.name(of: $0) } ?? "Nothing")
                        }
                        .disabled(isSending || isDone)
                    } footer: {
                        Text("Let a rule go for this title alone.")
                    }
                }
                copies
            }
            .navigationTitle("Choose a Copy")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    let finished = isDone || message != nil
                    Button(finished ? "Done" : "Cancel", systemImage: finished ? "checkmark" : "xmark") { dismiss() }
                        .disabled(isSending)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSending {
                        ProgressView()
                    } else if !isDone {
                        Button("Download") { download() }
                            .buttonStyle(.glassProminent)
                            .disabled(picked == nil || list?.canChoose != true)
                            .confirmationDialog("Download a copy that was turned down?", isPresented: Binding(
                                get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                                titleVisibility: .visible, presenting: confirming) { copy in
                                Button("Download") { Task { await take(copy) } }
                            } message: { copy in
                                Text(copy.turnedDown + ".")
                            }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) { outcome }
            .navigationDestination(for: Page.self) { _ in
                if let list { allowOnce(list).safeAreaInset(edge: .bottom) { if sendFailure != nil { outcome } } }
            }
        }
        .animation(Motion.appear, value: message)
        .animation(Motion.appear, value: sendFailure)
        .interactiveDismissDisabled(isSending)
        .task(id: reads) { await load() }
    }

    /// What Download or Allow Once did, or why it couldn't.
    @ViewBuilder private var outcome: some View {
        if let line = sendFailure ?? message {
            Outcome(line, isDone: sendFailure == nil)
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .glassEffect(.regular, in: .capsule)
                .padding()
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    /// Allow Once's page: the rules that turned copies down, as switches, and the button that lets the ones switched on
    /// go. It goes back to the copies once the server has done it; going back without it changes nothing.
    private func allowOnce(_ list: CopyList) -> some View {
        let left = list.copies.count { $0.passes(letting: letting) }
        return List {
            Section {
                ForEach(list.rules) { rule in
                    Toggle(isOn: Binding(get: { letting.contains(rule.id) },
                                         set: { if $0 { letting.insert(rule.id) } else { letting.remove(rule.id) } })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(rule.name)
                            Text(rule.detail).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .disabled(!list.canAllow || isSending)
                }
            } footer: {
                Text(list.selector ? "Let go for this title alone, until a copy starts downloading."
                                   : "Let go for this title alone, to download the best copy they let through.")
            }
            Section {
                Button(list.selector ? (letting.isEmpty && !allowed.isEmpty ? "Use the Usual Rules" : "Look Again With These") : "Download the Best Fit") {
                    Task { await allow() }
                }
                .disabled(!list.canAllow || isSending || (list.selector ? letting == allowed : letting.isEmpty))
            } footer: {
                if !letting.isEmpty {
                    Text("With these let go, there \(left == 0 ? "is still no copy" : left == 1 ? "is 1 copy" : "are \(left) copies") to try.")
                }
            }
        }
        .navigationTitle("Allow Once")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(isSending)
        .toolbar { if isSending { ToolbarItem(placement: .confirmationAction) { ProgressView() } } }
        .onDisappear { letting = allowed }
    }

    @ViewBuilder private var copies: some View {
        if let list {
            if list.copies.isEmpty {
                ContentUnavailableView("No Copies Found", systemImage: "magnifyingglass",
                                       description: Text("\(list.app) found no copies on the indexers just now."))
                    .listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(list.copies.sorted { $0.order < $1.order }) { copy in
                        Button { selection = copy.id } label: { row(copy) }
                            .buttonStyle(.plain)
                            .disabled(isSending || isDone)
                    }
                }
            }
        } else if let failure {
            Section {
                Outcome(failure)
                Button("Try Again") { reads += 1 }
            }
        } else {
            VStack(spacing: 10) {
                ProgressView()
                Text("Looking for copies. This can take up to a minute.").font(.footnote).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 30)
            .listRowBackground(Color.clear)
        }
    }

    /// Its name, "1080p Bluray · 3.6 GB · 27 seeders · 1337x", then what turned it down.
    private func row(_ copy: CopyList.Copy) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(copy.title).font(.subheadline).lineLimit(size.isAccessibilitySize ? nil : 3)
                Facts(copy.facts).font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                if copy.blocks.isEmpty {
                    Outcome("Passes every rule", isDone: true).font(.footnote).foregroundStyle(.secondary)
                } else {
                    Text(copy.turnedDown)
                        .font(.footnote)
                        .foregroundStyle(copy.passes(letting: allowed) ? Color.secondary : .amber)
                }
            }
            Spacer(minLength: 8)
            Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint)
                .opacity(selection == copy.id ? 1 : 0)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selection == copy.id ? .isSelected : [])
    }

    private func load() async {
        list = nil
        failure = nil
        do {
            let found: CopyList = try await Helper.call("copies", fields, timeout: 240)
            list = found
            letting = Set(found.allowed)
            allowedNow = nil
            // tests/phone-screens.py: "bypass:allow" opens Allow Once with its first two rules switched on;
            // "bypass:confirm" picks the first copy turned down and presses Download, for its question.
            if Preview.word("bypass") == "allow" {
                letting.formUnion(found.rules.prefix(2).map(\.id))
                path = [.allowOnce]
            }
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
            path = []
        } catch {
            sendFailure = changeProblem(error)
        }
        await RequestStore.shared.load()
    }
}
