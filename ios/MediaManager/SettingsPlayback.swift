import SwiftUI

/// How movies and shows play: the audio and subtitles, Up Next and intros, kept on the server for every device; and the
/// quality this phone streams at on Wi-Fi and on cellular data, its own.
struct PlaybackSettings: View {
    @AppStorage("streamQuality") private var wifi = Player.Quality.automatic.rawValue
    @AppStorage("streamQualityCellular") private var cellular = Player.Quality.automatic.rawValue

    var body: some View {
        let prefs = Preferences.shared.values
        List {
            Section {
                Picker("Language", selection: Preferences.binding(\.audioLanguage)) {
                    Text("Original").tag("original")
                    languages
                }
            } header: {
                AllDevicesHeader("Audio")
            } footer: {
                Text(prefs.audioLanguage == "original" ? "The language the movie or show was made in, when the file has it."
                     : "When the file has it. Otherwise, the language it was made in.")
            }
            Section {
                Picker("Show", selection: Preferences.binding(\.subtitles)) {
                    Text("Automatic").tag("automatic")
                    Text("Always").tag("always")
                    Text("Off").tag("off")
                }
                if prefs.subtitles != "off" {
                    Picker("Language", selection: Preferences.binding(\.subtitleLanguage)) { languages }
                }
            } header: {
                AllDevicesHeader("Subtitles")
            } footer: {
                if prefs.subtitles == "automatic" {
                    let name = Preferences.languageName(prefs.subtitleLanguage)
                    Text("Automatic: on when the audio isn’t \(name). Otherwise, only for lines in other languages.")
                }
            }
            Section {
                Toggle("Play Next Episode", isOn: Preferences.binding(\.playNextEpisode)).tint(.green)
                Toggle("Skip Intros and Recaps", isOn: Preferences.binding(\.skipIntros)).tint(.green)
                NavigationLink(value: SettingsPage.remembered) {
                    LabeledContent("Remembered Picks", value: prefs.tracks.isEmpty ? "None" : showCount(prefs.tracks.count))
                }
            } header: {
                AllDevicesHeader("TV Shows")
            }
            Section("Streaming on This \(Helper.device)") {
                quality("On Wi-Fi", $wifi)
                quality("On Cellular", $cellular)
            }
        }
        .navigationTitle("Playback")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var languages: some View {
        ForEach(Preferences.languages, id: \.self) { Text(Preferences.languageName($0)).tag($0) }
    }

    private func quality(_ title: String, _ selection: Binding<Int>) -> some View {
        Picker(title, selection: selection) {
            ForEach(Player.Quality.allCases) { Text($0.name).tag($0.rawValue) }
        }
    }
}

/// The audio and subtitles remembered for each show, on every device, to forget one by one or all at once.
struct RememberedPicks: View {
    @Environment(Store.self) private var store
    @State private var isForgettingAll = false

    var body: some View {
        let rows = Preferences.shared.values.tracks.map { (id: $0.key, name: name(of: $0.key), picks: $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        List {
            if !rows.isEmpty {
                Section {
                    ForEach(rows, id: \.id) { row in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.name)
                            Text(words(row.picks)).font(.subheadline).foregroundStyle(.secondary)
                        }
                        .swipeActions {
                            Button("Forget", role: .destructive) { Preferences.shared.forget([row.id]) }
                        }
                    }
                } footer: {
                    Text("Each show plays with the audio and subtitles last picked in it, on every device.")
                }
                Section {
                    Button("Forget All…", role: .destructive) { isForgettingAll = true }
                        .confirmationDialog("Forget the audio and subtitles picked in \(rows.count == 1 ? "1 show" : "\(rows.count) shows")?",
                                            isPresented: $isForgettingAll, titleVisibility: .visible) {
                            Button("Forget All", role: .destructive) { Preferences.shared.forget(rows.map(\.id)) }
                        } message: {
                            Text("Every show plays with Playback’s audio and subtitles again, on every device.")
                        }
                }
            }
        }
        .overlay {
            if rows.isEmpty {
                ContentUnavailableView("No Remembered Picks", systemImage: "captions.bubble",
                                       description: Text("Audio and subtitles you pick in a show are remembered for it."))
            }
        }
        .navigationTitle("Remembered Picks")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// Its name in the library, by Jellyfin's ID as the show's episodes give it, else as a download of it has it.
    private func name(of show: String) -> String {
        if let found = store.library?.shows?.first(where: { store.episodes[$0.tvdbId]?.show == show }) { return found.title }
        if let kept = Downloaded.shared.titles.first(where: { $0.kept.show == show }),
           let name = kept.kept.subtitle.components(separatedBy: " · ").first, !name.isEmpty { return name }
        return "A Show Not in the Library"
    }

    private func words(_ picks: Preferences.Picks) -> String {
        [picks.audio.map { Preferences.languageName($0) + " Audio" },
         picks.subtitles.map { $0 == "off" ? "Subtitles Off" : Preferences.languageName($0) + " Subtitles" }]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

extension Preferences {
    /// One of them as a control's value: a change goes to every device.
    static func binding<Value>(_ key: WritableKeyPath<Values, Value>) -> Binding<Value> {
        Binding { shared.values[keyPath: key] } set: { value in shared.change { $0[keyPath: key] = value } }
    }

    /// Page Turning, as the reader lists it: "slide", "none", or "scroll" for Scrolling View.
    static var pageTurning: Binding<String> {
        Binding { shared.values.readerScrolls ? "scroll" : shared.values.readerPageTurn } set: { choice in
            shared.change {
                $0.readerScrolls = choice == "scroll"
                if choice != "scroll" { $0.readerPageTurn = choice }
            }
        }
    }
}

private func showCount(_ count: Int) -> String { count == 1 ? "1 Show" : "\(count) Shows" }
