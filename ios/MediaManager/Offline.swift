import SwiftUI

// How the screens look while the server can't be reached (Reach): one quiet line, and only what is on this phone.

/// The quiet line at the top of a screen while the server can't be reached, with Try Again. Nothing while it can.
struct OfflineNote: View {
    /// The page's side margin, on the iPad's pages; the system's when nil.
    var margin: CGFloat?

    var body: some View {
        let reach = Reach.shared
        if !reach.isOnline {
            HStack(spacing: 8) {
                Image(systemName: "icloud.slash")
                Text("Offline · Your downloads still play")
                Spacer(minLength: 8)
                if reach.isChecking {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Try Again") { Task { await reach.check() } }
                        .foregroundStyle(.tint)
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.horizontal, margin)
            .transition(.opacity)
        }
    }
}

/// Where a page's Play would be, offline, for a title not on this phone.
struct NotOnThisDevice: View {
    /// On an iPad page's picture: at its start, as large as the facts above it.
    var onPicture = false

    var body: some View {
        Text("Not on this \(UIDevice.current.model) · Plays when \(Helper.serverName) is back")
            .font(onPicture ? .subheadline : .footnote).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: onPicture ? .leading : .center)
    }
}

/// A book's download button, as a movie's (DownloadButton): one Download keeps every format it has, the audiobook
/// with the downloads and the ebook with the reader.
struct BookDownloadButton: View {
    let book: BookLibrary.Book

    var body: some View {
        if let audio = book.audiobook {
            DownloadButton(playable: .book(audio.item, picture: book.picture), title: book.title, subtitle: book.authors.joined(separator: ", "),
                           choices: [], round: true, ebook: book.ebook?.item)
        } else if let ebook = book.ebook?.item {
            let reader = Reader.shared
            Group {
                if reader.kept.contains(ebook) {
                    Menu {
                        Button("Remove Download", systemImage: "trash", role: .destructive) { reader.forget(ebook) }
                    } label: {
                        DownloadButton.look(Image(systemName: "checkmark"))
                    }
                    .accessibilityLabel("Downloaded")
                } else if reader.keeping.contains(ebook) {
                    DownloadButton.look(ProgressView())
                } else if Reach.shared.isOnline {
                    Button { Task { await reader.keep(ebook, audio: nil, title: book.title) } } label: {
                        DownloadButton.look(Image(systemName: "arrow.down"))
                    }
                    .accessibilityLabel("Download")
                }
            }
            .buttonStyle(.plain)
        }
    }
}

extension Playable.Kind {
    /// What stands for it where it has no picture.
    var symbol: String {
        switch self {
        case .movie: "film"
        case .episode: "tv"
        case .book: "headphones"
        }
    }
}

/// An offline screen with nothing on this phone to show.
struct NothingDownloaded: View {
    var message = "Download movies\(ServerParts.shared.has("books") ? ", episodes and books" : " and episodes") from their pages to have them without \(Helper.serverName)."

    var body: some View {
        EmptyScreen(title: "Nothing Downloaded", symbol: "arrow.down.circle", message: message)
    }
}

extension Store {
    /// Whether a screen shows it: everything online, only what is on this phone offline.
    func isShown(_ movie: Library.Movie) -> Bool {
        Reach.shared.isOnline || Downloaded.shared.title(for: .movie(movie.tmdbId)) != nil
    }

    func isShown(_ show: Library.Show) -> Bool { Reach.shared.isOnline || hasDownloads(show) }

    func isShown(_ episode: Episodes.Episode) -> Bool {
        Reach.shared.isOnline || Downloaded.shared.title(for: .episode(episode.id)) != nil
    }

    func isShown(_ book: BookLibrary.Book) -> Bool { Reach.shared.isOnline || canListen(book) || canRead(book) }

    /// Whether the book's audiobook plays: online, or downloaded.
    func canListen(_ book: BookLibrary.Book) -> Bool {
        book.audiobook.map { Reach.shared.isOnline || Downloaded.shared.title(for: .book($0.item)) != nil } ?? false
    }

    /// Whether the book's ebook opens: online, or downloaded.
    func canRead(_ book: BookLibrary.Book) -> Bool {
        book.ebook.map { Reach.shared.isOnline || Reader.shared.kept.contains($0.item) } ?? false
    }

    /// Whether any of the show's episodes is on this phone, by its episodes as last read.
    func hasDownloads(_ show: Library.Show) -> Bool {
        episodes[show.tvdbId]?.episodes.contains { Downloaded.shared.title(for: .episode($0.id)) != nil } == true
    }

    /// The audiobooks part way through, the last listened to first; offline, those on this phone,
    /// by where the person got to here.
    var listening: [BookLibrary.Book] {
        let all = books?.books ?? []
        guard Reach.shared.isOnline else {
            return Downloaded.shared.partWay.filter { $0.playable.kind == .book }
                .compactMap { title in all.first { $0.audiobook?.item == title.playable.id } }
        }
        return all.filter { $0.audiobook?.resumeAt != nil && ($0.audiobook?.heard ?? 1) > 0 }
            .sorted { ($0.audiobook?.heard ?? 0) > ($1.audiobook?.heard ?? 0) }
    }

    /// Pulled down: read everything again, or offline, ask whether the server is back (which reads everything). A
    /// screen named has its answers read anew in one reply first, which `read`'s calls
    /// are then answered with (Screens).
    func pulled(_ screen: String? = nil, _ read: () async -> Void) async {
        guard Reach.shared.isOnline else { return await Reach.shared.check() }
        if let screen { await Screens.shared.load([screen], fresh: true) }
        await read()
    }
}

extension Downloaded {
    /// Where to resume a title on this phone, by where the person got to here: offline, the
    /// library's place is as last read.
    func resumePoint(of playable: Playable) -> Double? {
        guard let title = title(for: playable), title.place > 0, title.place < title.kept.duration * 0.9 else { return nil }
        return title.place
    }

    /// Where to resume an audiobook: as Audiobookshelf has it, or offline, where the person got to on this phone.
    func resumeAt(_ audio: BookLibrary.Book.Audiobook) -> Double? {
        Reach.shared.isOnline ? audio.resumeAt : resumePoint(of: .book(audio.item))
    }

    /// "12 hr 5 min left" in an audiobook, from where to resume it.
    func left(_ audio: BookLibrary.Book.Audiobook) -> String {
        Duration.seconds(max(audio.duration - (resumeAt(audio) ?? 0), 60)).formatted(.units(allowed: [.hours, .minutes], width: .narrow))
            + " left"
    }

    /// "42% · 12 hr 5 min left", or "Finished": as Audiobookshelf has it, or offline, from where
    /// the person got to on this phone.
    func progress(_ audio: BookLibrary.Book.Audiobook) -> String? {
        guard !Reach.shared.isOnline else { return audio.progress.map { audio.finished == true ? $0 : $0 + " · " + audio.left } }
        return resumeAt(audio).map { min($0 / max(audio.duration, 1), 0.99).formatted(.percent.precision(.fractionLength(0))) + " · " + left(audio) }
    }

    /// Whether every format the book has is on this phone.
    func isKept(_ book: BookLibrary.Book) -> Bool {
        book.audiobook.map { title(for: .book($0.item)) != nil } != false && book.ebook.map { Reader.shared.kept.contains($0.item) } != false
    }

    /// What is on this phone part way through, the last watched first.
    var partWay: [Title] {
        titles.filter { resumePoint(of: $0.playable) != nil }.sorted { ($0.unsent ?? $0.added) > ($1.unsent ?? $1.added) }
    }

    /// The books on this phone by their ebook alone, by title. One with its audiobook is among the titles.
    var ebooksAlone: [BookLibrary.Book] {
        (Store.shared.books?.books ?? []).filter { book in
            book.ebook.map { Reader.shared.kept.contains($0.item) } == true && book.audiobook.flatMap { title(for: .book($0.item)) } == nil
        }
        .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
}

/// Where to resume: as Jellyfin has it, or offline, where the person got to on this phone.
func resumeAt(_ viewing: Viewing?, _ playable: Playable) -> Double? {
    Reach.shared.isOnline ? resumePoint(viewing) : Downloaded.shared.resumePoint(of: playable)
}

/// "Last answered 2:41 PM", or with its day when that wasn't today.
func lastAnswered(_ date: Date) -> String {
    "Last answered " + (Calendar.current.isDateInToday(date) ? date.formatted(date: .omitted, time: .shortened)
                                                             : date.formatted(date: .abbreviated, time: .shortened))
}
