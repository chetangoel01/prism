import SwiftUI

// What the iPhone app's player, store and helper (compiled here from ios/MediaManager) ask of the parts the Apple TV
// doesn't have: downloads, notifications, the ebook reader. A TV keeps nothing to play offline (tvOS gives an app no
// lasting storage beyond its caches), so each answers as a phone with nothing downloaded would.

/// Downloads to this device: none on a TV. `Title` has no values, so the player's branches for a download never run.
@Observable final class Downloaded {
    static let shared = Downloaded()

    enum Title {
        var kept: Kept { switch self {} }
    }
    struct Kept { let subtitles: [Playback.Subtitles] }

    /// The quality picked for streaming is kept under the Wi-Fi key: a TV has no cellular.
    let onWiFi = true

    func title(for playable: Playable) -> Title? { nil }
    func playback(of title: Title, fromStart: Bool) async -> Playback { switch title {} }
    func subtitles(of id: String, index: Int) -> String? { nil }
    func follow(_ action: String, _ output: Data) {}
    func note(_ position: Double, for id: String) {}
    func watched(_ id: String) {}
    func unwatched(_ playable: Playable) {}
    func sendPlaces() async {}
    func packNext() {}
    func sweep() {}
    func appeared() {}
    func reachable() {}
}

/// Notifications: none on a TV.
@Observable final class Notifier {
    static let shared = Notifier()
    var store: Store?
    func notice(_ list: DownloadList) {}
    func notice(joining: [JoinRequest]) {}
    func notice(_ vpn: VPN) {}
    func notice(_ requests: RequestList) {}
}

/// Books' pages, which the TV doesn't have yet: what the server reads ahead for them is let go.
final class BookAbouts {
    static let shared = BookAbouts()
    func keep(_ about: BookAbout, for id: String) {}
}

/// The ebook reader's states, as the server names them in a book's `bookAbout`.
nonisolated enum ReadAlong {
    enum State: String, Decodable {
        case ready, aligning, failed, unavailable
        case idle = "none"
    }
}

/// One way a movie or an episode can download, as the library lists them. A TV doesn't download.
nonisolated struct DownloadChoice: Codable, Hashable, Identifiable, Sendable {
    let height: Int
    let label: String
    let size: Int
    var id: Int { height }
}

/// One line of subtitles and when it is on screen: for a download's subtitles, which a TV never has.
nonisolated struct Cue: Sendable {
    let start, end: Double
    let text: String
    static func all(_ vtt: String) -> [Cue] { [] }
}

/// What tv/screens.py asks the app to show, so each screen can be photographed without the remote, as the iPhone's
/// Preview. MEDIA_MANAGER_STATE holds words such as "connect:http://127.0.0.1:4178" (Connect, for that server),
/// "join:1" (Connect's button, pressed once), "tab:movies", "tab:shows", "tab:search" or "tab:settings",
/// "open:movie" or "open:show" (the first in the library's page), "search:dune", "play:movie" or "play:episode",
/// "at:60" (seconds in) and "subtitles:eng".
nonisolated enum Preview {
    private static let words = (ProcessInfo.processInfo.environment["MEDIA_MANAGER_STATE"] ?? "").split(separator: " ")

    static func word(_ name: String) -> String? {
        words.first { $0.hasPrefix(name + ":") }.map { String($0.dropFirst(name.count + 1)) }
    }

    static func number(_ name: String) -> Int? { word(name).flatMap(Int.init) }

    static var isOn: Bool { !words.isEmpty }
}

nonisolated func fileSize(_ bytes: Int) -> String { bytes.formatted(.byteCount(style: .file, spellsOutZero: false)) }

/// Where to resume, if the person stopped part way. Jellyfin keeps no point near either end.
nonisolated func resumePoint(_ viewing: Viewing?) -> Double? {
    guard let viewing, viewing.position > 0, !viewing.played else { return nil }
    return viewing.position
}

func seasonCount(_ show: Library.Show) -> String {
    let count = show.seasons.count(where: { $0.number > 0 })
    return count == 0 ? "" : count == 1 ? "1 season" : "\(count) seasons"
}

extension Library.Movie {
    /// "4K Dolby Vision", "4K HDR", "4K", or nothing.
    var qualityNote: String { pictureQuality(label: label, range: video?.range ?? "") }
}

nonisolated func speed(_ bytes: Int) -> String { fileSize(bytes) + "/s" }

/// The iPad's button that shrinks a little while it is pressed, for the book downloads' rows in Sources/Discover.swift,
/// which the TV doesn't show.
struct Pressable: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed ? 0.97 : 1)
    }
}
