import SwiftUI

/// What Discover shows, on every device: the streaming services the person has, and whether what is on them is left
/// out; the sites' ratings; and the seasons a show's request starts with.
struct DiscoverSettings: View {
    @State private var services: [StreamingService] = []

    var body: some View {
        let prefs = Preferences.shared.values
        List {
            Section {
                ForEach(services) { service in
                    Toggle(isOn: Binding(get: { prefs.services.contains(service.id) }, set: { _ in toggle(service) })) {
                        Label { Text(service.name) } icon: { ServiceLogo(service: service) }
                    }
                    .tint(.green)
                }
            } header: {
                AllDevicesHeader("Your Streaming Services")
            }
            Section {
                Toggle("Hide What’s on Them", isOn: Preferences.binding(\.hideOnServices))
                    .tint(.green)
                    .disabled(prefs.services.isEmpty)
            } footer: {
                Text("Titles on your services say so, and Discover can leave them out.")
            }
            Section {
                rating("IMDb", "imdb")
                rating("Rotten Tomatoes", "rottenTomatoes")
                rating("Letterboxd", "letterboxd")
                rating("Hardcover", "hardcover")
            } header: {
                AllDevicesHeader("Ratings")
            }
            Section {
                Picker("A Show’s Seasons", selection: Preferences.binding(\.showSeasons)) {
                    Text("All").tag("all")
                    Text("Latest").tag("latest")
                    Text("First").tag("first")
                }
            } header: {
                AllDevicesHeader("Requests")
            } footer: {
                Text("What a show’s request starts with ticked: All, Latest or First.")
            }
        }
        .navigationTitle("Discover")
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadServices() }
    }

    private func rating(_ name: String, _ site: String) -> some View {
        Toggle(name, isOn: Binding { Preferences.shared.values.ratings[site] ?? true } set: { on in
            Preferences.shared.change { $0.ratings[site] = on }
        })
        .tint(.green)
    }

    private func toggle(_ service: StreamingService) {
        Preferences.shared.change { values in
            if let index = values.services.firstIndex(of: service.id) { values.services.remove(at: index) } else { values.services.append(service.id) }
        }
    }

    /// The services Discover's Streaming Services lists: as Discover last read them, else from Explore's first page.
    private func loadServices() async {
        if let read: Discovery = Remembered.value("browse"), let listed = read.services, !listed.isEmpty {
            services = listed
            return
        }
        var fields = ExploreChoice().fields
        fields["page"] = 1
        if let found: Explored = try? await Helper.call("explore", fields, timeout: 40) { services = found.services ?? [] }
    }
}

/// A streaming service's logo as a row's icon, or a blank tile until it loads.
private struct ServiceLogo: View {
    let service: StreamingService

    var body: some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.quaternary)
            .overlay {
                if let image = service.picture.flatMap({ Pictures.shared.images[$0] }) {
                    Image(uiImage: image).resizable().scaledToFill()
                }
            }
            .frame(width: 30, height: 30)
            .clipShape(.rect(cornerRadius: 7, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(.separator, lineWidth: 0.5) }
            .task(id: service.picture) { if let picture = service.picture { await Pictures.shared.load(picture) } }
    }
}

/// Where a title streams, the person's own services first and said to be theirs: "On Netflix, which you have. Also on
/// Hulu."
struct StreamingLine: View {
    let streaming, yours: [String]

    var body: some View {
        // A service's other plans ("Netflix Standard with Ads") go with the one the person has.
        let others = streaming.filter { name in !yours.contains { name.hasPrefix($0) } }
        Group {
            if yours.isEmpty {
                Text("Streaming on \(names(streaming))")
            } else if others.isEmpty {
                Text("On \(names(yours)), which you have")
            } else {
                Text("On \(names(yours)), which you have. Also on \(names(others)).")
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }

    private func names(_ list: [String]) -> Text { Text(list.formatted(.list(type: .and))).fontWeight(.semibold) }
}
