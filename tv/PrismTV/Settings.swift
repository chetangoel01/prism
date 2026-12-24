import SwiftUI

/// The server this TV is connected to, how it plays, and Disconnect. Skip Intros, Play Next Episode and the
/// subtitles are kept on the server, so they are as on the person's other devices.
struct SettingsScreen: View {
    @State private var preferences = Preferences.shared
    @State private var quality = Player.Quality(rawValue: UserDefaults.standard.object(forKey: "streamQuality") as? Int ?? -1) ?? .automatic
    @State private var isDisconnecting = false

    var body: some View {
        NavigationStack {
            List {
                Section("Server") {
                    LabeledContent("Server", value: Helper.serverName)
                    if let address = Helper.pairing?.server.host() { LabeledContent("Address", value: address) }
                    LabeledContent("This Apple TV", value: Helper.deviceName)
                    LabeledContent("Status", value: Reach.shared.isOnline ? "Connected" : "Not answering")
                }
                Section {
                    Picker("Streaming Quality", selection: $quality) {
                        ForEach(Player.Quality.allCases) { Text($0.name).tag($0) }
                    }
                    .pickerStyle(.navigationLink)
                    .onChange(of: quality) { UserDefaults.standard.set(quality.rawValue, forKey: "streamQuality") }
                    Toggle("Skip Intros and Recaps", isOn: binding(\.skipIntros))
                    Toggle("Play Next Episode", isOn: binding(\.playNextEpisode))
                    Picker("Subtitles", selection: binding(\.subtitles)) {
                        Text("Automatic").tag("automatic")
                        Text("Always").tag("always")
                        Text("Off").tag("off")
                    }
                    .pickerStyle(.navigationLink)
                } header: {
                    Text("Playback")
                } footer: {
                    Text("Automatic plays the original at home and 12 Mbps HEVC away, stepping down when the connection is slower. Automatic subtitles come on when a title is in another language than yours, and for lines spoken in another language.")
                }
                Section {
                    Button("Disconnect This Apple TV", role: .destructive) { isDisconnecting = true }
                }
            }
            .frame(maxWidth: 1200)
            .frame(maxWidth: .infinity)
            .confirmationDialog("Disconnect this Apple TV from \(Helper.serverName)?", isPresented: $isDisconnecting) {
                Button("Disconnect", role: .destructive) { disconnect() }
            } message: {
                Text("To connect it again, an iPhone, iPad or Mac connected to \(Helper.serverName) allows it.")
            }
        }
    }

    private func binding<Value>(_ key: WritableKeyPath<Preferences.Values, Value>) -> Binding<Value> {
        Binding(get: { preferences.values[keyPath: key] }, set: { value in preferences.change { $0[keyPath: key] = value } })
    }

    /// The server forgets this TV's key, then the TV does. When the server didn't answer, Connect says it still lists
    /// this TV, as the iPhone's does.
    private func disconnect() {
        Task {
            let server = Helper.serverName
            var told = false
            if let id = Helper.pairing?.id {
                let removed: Nothing? = try? await Helper.call("removeDevice", ["id": id], timeout: 10)
                told = removed != nil
            }
            Connection.shared.forget()
            // A poll can meet the removed key first and say another device removed it; the person did it themselves.
            Connection.shared.notice = told ? nil
                : "\(server) didn’t answer, so it still lists this \(Helper.device). Remove it in Settings → Devices on another device."
        }
    }
}
