import SwiftUI

/// What the person can change about where they are in a title without playing it: mark a movie or an episode as watched,
/// or not, and take a title off Continue Watching. The server keeps both, so every device shows the same. Shared by the
/// Mac, iPhone and iPad.
@Observable final class Watched {
    static let shared = Watched()

    /// What was marked or taken off here, and when: off Continue Watching at once, not once the library has been read
    /// again. Playing one brings it back, as it does on the server.
    private var gone: [String: Date] = [:]

    /// A helper from before Dec 23, 2026, can do neither.
    static var isOffered: Bool { Reach.shared.isOnline && ServerParts.shared.release >= 6 }

    /// Whether a movie part way through is off Continue Watching.
    func hides(_ movie: Library.Movie) -> Bool { movie.left == true || isGone("movie:\(movie.tmdbId)", played: movie.viewing?.last) }

    /// Whether a show is, with when one of its episodes was last played.
    func hides(_ show: Library.Show, played: Double) -> Bool { isGone("show:\(show.tvdbId)", played: played) }

    private func isGone(_ key: String, played: Double?) -> Bool { gone[key].map { $0.timeIntervalSince1970 >= played ?? 0 } ?? false }

    /// As playing it to its end does, or as if it was never started. Either way it starts from the beginning next.
    func mark(_ playable: Playable, _ watched: Bool) {
        let isMovie = playable.kind == .movie
        let id: Any = isMovie ? Int(playable.id) ?? 0 : playable.id     // TMDB's number, or Jellyfin's id.
        change("markWatched", ["what": playable.kind.rawValue, "id": id, "watched": watched],
               hiding: isMovie ? "movie:" + playable.id : nil, episode: isMovie ? nil : playable.id) {
            if !watched { Downloaded.shared.unwatched(playable) }
        }
    }

    /// Off Continue Watching until it is played again. Where the person got to stays, so its page still says Resume.
    func leave(movie tmdb: Int) { change("leaveWatching", ["what": "movie", "id": tmdb], hiding: "movie:\(tmdb)") }
    func leave(show tvdb: Int) { change("leaveWatching", ["what": "show", "id": tvdb], hiding: "show:\(tvdb)") }

    /// How a card leaves its row and the ones after it close up. At once with Reduce Motion on.
    private static var leaving: Animation? {
        #if os(macOS)
        let isStill = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #else
        let isStill = UIAccessibility.isReduceMotionEnabled
        #endif
        return isStill ? nil : .smooth(duration: 0.3)
    }

    private func change(_ action: String, _ fields: [String: Any], hiding key: String?, episode: String? = nil,
                        done: @escaping () -> Void = {}) {
        if let key { withAnimation(Self.leaving) { gone[key] = .now } }
        Task {
            var problem: String?
            do {
                let _: Nothing = try await Helper.call(action, fields)
                done()
            } catch {
                if let key { gone[key] = nil }
                problem = changeProblem(error)
            }
            #if os(macOS)
            if let problem { Notifier.shared.store?.alert = problem }
            Player.shared.placeChanged()
            #else
            if let problem { Store.shared.alert = problem }
            await Store.shared.reread(afterMarking: episode)
            #endif
        }
    }
}

/// Mark as Watched, or Unwatched for one that is, in the menu of a movie or an episode; with `leave`, Remove from
/// Continue Watching after it, for a title that is there. Neither for a movie Jellyfin hasn't added yet.
struct WatchedItems: View {
    let playable: Playable
    let viewing: Viewing?
    /// "S1 E3" in the menu of something larger, such as its show.
    var name = ""
    var leave: (() -> Void)?

    var body: some View {
        if Watched.isOffered, let viewing {
            Button(["Mark", name, viewing.played ? "as Unwatched" : "as Watched"].filter { !$0.isEmpty }.joined(separator: " "),
                   systemImage: viewing.played ? "circle" : "checkmark.circle") {
                Watched.shared.mark(playable, !viewing.played)
            }
            if let leave { Button("Remove from Continue Watching", systemImage: "minus.circle", action: leave) }
        }
    }
}

/// On the picture of a movie or an episode that has been watched, at its top right: the one mark for it, everywhere.
struct WatchedTick: View {
    var body: some View {
        Image(systemName: "checkmark")
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 22, height: 22)
            .background(.black.opacity(0.6), in: .circle)
            .accessibilityLabel("Watched")
    }
}

extension Library.Movie {
    var isWatched: Bool { viewing?.played == true }
    /// Whether Play works: once Jellyfin has its file, or at once when this device does.
    @MainActor var canPlay: Bool { ready != false || Downloaded.shared.title(for: .movie(tmdbId)) != nil }
    /// Under Getting Ready, which stands where Play will be.
    static let canPlaySoon = "Just finished downloading. It can play in a minute or two."
}
