import SwiftUI

// How the window looks while the server can't be reached (Reach): one quiet line under the tabs, and only what is on
// this Mac. As the iPhone's Offline.swift.

/// The quiet line under the tabs while the server can't be reached, with Try Again. Nothing while it can.
struct OfflineNote: View {
    var body: some View {
        let reach = Reach.shared
        if !reach.isOnline {
            HStack(spacing: 8) {
                Image(systemName: "icloud.slash")
                Text("Offline · Your downloads still play")
                if reach.isChecking {
                    ProgressView().controlSize(.mini)
                } else {
                    Button("Try Again") { Task { await reach.check() } }.buttonStyle(QuietLink())
                }
                Spacer(minLength: 0)
            }
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
            .frame(height: 20)
            .padding(.horizontal, Look.page)
            .padding(.top, 8)
            .padding(.bottom, 4)
            .transition(.opacity)
        }
    }
}

/// Where a page's Play would be, offline, for a title not on this Mac.
struct NotOnThisMac: View {
    var body: some View {
        Text("Not on this Mac · Plays when \(Helper.serverName) is back").font(.system(size: 14)).foregroundStyle(.secondary)
    }
}

/// An offline screen with nothing on this Mac to show.
struct NothingDownloaded: View {
    var message = "Download movies\(ServerParts.shared.has("books") ? ", episodes and books" : " and episodes") from their pages to have them without \(Helper.serverName)."

    var body: some View {
        ContentUnavailableView("Nothing Downloaded", systemImage: "arrow.down.circle", description: Text(message))
    }
}

extension Downloaded {
    /// Whether a screen shows it: everything online, only what is on this Mac offline.
    func isShown(_ movie: Library.Movie) -> Bool { Reach.shared.isOnline || title(for: .movie(movie.tmdbId)) != nil }

    func isShown(_ show: Library.Show) -> Bool { Reach.shared.isOnline || hasEpisodes(of: show) }

    func isShown(_ episode: Episodes.Episode) -> Bool { Reach.shared.isOnline || title(for: .episode(episode.id)) != nil }

    func isShown(_ book: BookLibrary.Book) -> Bool { Reach.shared.isOnline || canListen(book) || canRead(book) }

    /// Whether the book's audiobook plays: online, or downloaded.
    func canListen(_ book: BookLibrary.Book) -> Bool {
        book.audiobook.map { Reach.shared.isOnline || title(for: .book($0.item)) != nil } ?? false
    }

    /// Whether the book's ebook opens: online, or downloaded.
    func canRead(_ book: BookLibrary.Book) -> Bool {
        book.ebook.map { Reach.shared.isOnline || Reader.shared.kept.contains($0.item) } ?? false
    }

    /// Whether every format the book has is on this Mac.
    func isKept(_ book: BookLibrary.Book) -> Bool {
        book.audiobook.map { title(for: .book($0.item)) != nil } != false && book.ebook.map { Reader.shared.kept.contains($0.item) } != false
    }

    /// Whether any of the show's episodes is on this Mac: by the show's poster each was downloaded with from its page,
    /// else by the show's name each was kept with.
    func hasEpisodes(of show: Library.Show) -> Bool {
        titles.contains { title in
            title.playable.kind == .episode
                && ((show.picture != nil && title.picture == show.picture)
                    || OnThisMac.names(title.kept.title, title.kept.subtitle, .episode).0 == show.title)
        }
    }

    /// Where to resume a title on this Mac, by where the person got to here: offline, the
    /// library's place is as last read.
    func resumePoint(of playable: Playable) -> Double? {
        guard let title = title(for: playable), title.place > 0, title.place < title.kept.duration * 0.9 else { return nil }
        return title.place
    }

    /// Where to resume an audiobook: as Audiobookshelf has it, or offline, where the person got to on this Mac.
    func resumeAt(_ audio: BookLibrary.Book.Audiobook) -> Double? {
        Reach.shared.isOnline ? audio.resumeAt : resumePoint(of: .book(audio.item))
    }

    /// "12 hr 5 min left" in an audiobook, from where to resume it.
    func left(_ audio: BookLibrary.Book.Audiobook) -> String { timeLeft(audio.duration - (resumeAt(audio) ?? 0)) }

    /// What is on this Mac part way through, the last watched first.
    var partWay: [Title] {
        titles.filter { resumePoint(of: $0.playable) != nil }.sorted { ($0.unsent ?? $0.added) > ($1.unsent ?? $1.added) }
    }

    /// The books on this Mac by their ebook alone, by title. One with its audiobook is among the titles.
    var ebooksAlone: [BookLibrary.Book] {
        (BookShelf.shared.books ?? []).filter { book in
            book.ebook.map { Reader.shared.kept.contains($0.item) } == true && book.audiobook.flatMap { title(for: .book($0.item)) } == nil
        }
        .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
}

/// Where to resume a movie or an episode: as Jellyfin has it, or offline, where the person got to on this Mac.
func resumeAt(_ viewing: Viewing?, _ playable: Playable) -> Double? {
    Reach.shared.isOnline ? viewing.flatMap(resumePoint) : Downloaded.shared.resumePoint(of: playable)
}

/// A book's Download, Stop Download or Remove Download, as a movie's (DownloadItems): one Download keeps every format
/// it has, the audiobook with the downloads and the ebook with the reader.
struct BookDownloadItems: View {
    let book: BookLibrary.Book

    var body: some View {
        let downloads = Downloaded.shared
        let audio = book.audiobook.map { Playable.book($0.item, picture: book.picture) }
        let state = audio.map(downloads.state(of:)) ?? .none
        if let audio, state != .none, state != .kept {
            Button("Stop Download", systemImage: "stop.circle") { downloads.cancel(audio) }
        } else if downloads.isKept(book) {
            Button("Remove Download", systemImage: "minus.circle") {
                if let title = audio.flatMap(downloads.title(for:)) { downloads.remove(title) }     // The ebook goes with it.
                if let ebook = book.ebook { Reader.shared.forget(ebook.item) }
            }
        } else if Reach.shared.isOnline {
            Button("Download to This Mac", systemImage: "arrow.down.circle") {
                if let audio, state == .none { downloads.download(audio, title: book.title, subtitle: book.author, height: 0) }
                if let ebook = book.ebook, !Reader.shared.kept.contains(ebook.item) {
                    Task { await Reader.shared.keep(ebook.item, audio: book.audiobook?.item, title: book.title) }
                }
            }
        }
    }
}

/// "Last answered 2:41 PM", or with its day when that wasn't today.
func lastAnswered(_ date: Date) -> String {
    "Last answered " + (Calendar.current.isDateInToday(date) ? date.formatted(date: .omitted, time: .shortened)
                                                             : date.formatted(date: .abbreviated, time: .shortened))
}
