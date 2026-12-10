import SwiftUI

/// Loads posters and covers, and keeps each on this device (PictureShelf), so they show at once after a restart. Each ID
/// names one of the sites below, a book download or a library book, so nothing the server sends can point the app
/// anywhere else. As the Mac app's Pictures.
@Observable final class Pictures {
    static let shared = Pictures()

    private struct Cover: Decodable { let image: String? }

    /// A cover the server sent is read again, quietly, the first time it shows after it has been kept this long.
    private static let freshFor: TimeInterval = 24 * 3600

    private(set) var images: [String: UIImage] = [:]
    @ObservationIgnored private var loading: [String: Task<Void, Never>] = [:]
    /// Pictures on their way to the shelf ahead of showing (`prefetch`).
    @ObservationIgnored private var prefetching: [String: Task<Void, Never>] = [:]
    /// Pictures not on show because their source didn't answer, to ask for again (`retry`).
    @ObservationIgnored private var missed: Set<String> = []
    @ObservationIgnored private var retried = Date.distantPast
    @ObservationIgnored private let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.httpCookieStorage = nil
        // The shelf keeps them. A second copy in a URLCache would only take the space twice.
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 20
        return URLSession(configuration: configuration)
    }()

    private init() {
        Task.detached(priority: .background) {
            Remembered.forgetCovers()
            await PictureShelf.tidy()
        }
    }

    /// A download's poster, kept on this phone, so it shows without the server or the internet.
    func keep(_ image: UIImage, as id: String) { images[id] = image }

    /// What this device kept shows at once. A site's picture never changes under its name (a new poster is a new name),
    /// so it is read only once; a cover the server sent can change there, so one kept over a day is then read again,
    /// quietly, and replaced if it changed. Offline, or when the server doesn't answer, the kept one stays. A load
    /// carries on when the view that asked goes away, and a second view asking for the same picture waits for it.
    func load(_ id: String) async {
        guard images[id] == nil else { return }
        let task = loading[id] ?? Task {
            defer { loading[id] = nil }
            // One already on its way to the shelf is waited for, rather than asked for twice.
            if let coming = prefetching[id] { await coming.value }
            let kept = await PictureShelf.kept(id)
            var shown: UIImage?
            if let kept { shown = await Self.decoded(kept.data) }
            if let shown {
                // Kept on this device, it shows at once without fading in, as if it had been there all along: a page
                // opening on a backdrop on the shelf has it in place as it slides in.
                var still = Transaction()
                still.disablesAnimations = true
                withTransaction(still) { images[id] = shown }
            }
            if let kept, shown != nil, !Self.changes(id) || kept.age < Self.freshFor {
                // Shown again, so among the last to go when the shelf is full. Marked at most once a day.
                if kept.age >= Self.freshFor { await PictureShelf.touch(id) }
                return
            }
            let data: Data
            switch await ask(id) {
            case .picture(let sent): data = sent
            case .nothing: return
            case .unanswered:
                if images[id] == nil { missed.insert(id) }
                return
            }
            if data == kept?.data { return await PictureShelf.touch(id) }
            guard let image = await Self.decoded(data) else { return }
            images[id] = image
            await PictureShelf.keep(data, as: id)
        }
        loading[id] = task
        await task.value
    }

    /// Puts a picture on this device's shelf ahead of its showing, without decoding it, so it shows at once when
    /// scrolled to: the rest of a screen's pictures (Screens). Nothing for one kept, on show or on its way.
    func prefetch(_ id: String) async {
        guard images[id] == nil, loading[id] == nil, prefetching[id] == nil, !(await PictureShelf.has(id)) else { return }
        let task = Task {
            defer { prefetching[id] = nil }
            guard case .picture(let data) = await ask(id) else { return }
            await PictureShelf.keep(data, as: id)
        }
        prefetching[id] = task
        await task.value
    }

    /// Asks again for the pictures whose source didn't answer, as the server answers again: Reach calls this with each
    /// answer. At most every 30 seconds, as the internet a site's picture needs can be away while the server answers.
    func retry() {
        guard !missed.isEmpty, Date.now.timeIntervalSince(retried) > 30 else { return }
        retried = .now
        let ids = missed
        missed = []
        for id in ids { Task { await load(id) } }
    }

    /// Whether the picture under this ID can change: a cover the server sends, from a book download or the library.
    private static func changes(_ id: String) -> Bool { id.hasPrefix("download:") || id.hasPrefix("library:") }

    /// Decoded off the main thread, so a shelf scrolls while its posters arrive.
    @concurrent private static func decoded(_ data: Data) async -> UIImage? {
        guard let image = UIImage(data: data), image.size.width > 1 else { return nil }
        return await image.byPreparingForDisplay() ?? image
    }

    /// What came of asking a picture's source: the picture, an answer without one (no cover, or none at that name), or
    /// no answer at all, which is asked again later.
    private enum Asked { case picture(Data), nothing, unanswered }

    private func ask(_ id: String) async -> Asked {
        var cover: (action: String, fields: [String: Any])?
        if id.hasPrefix("download:") { cover = ("bookCover", ["hash": String(id.dropFirst(9))]) }
        if id.hasPrefix("library:") { cover = ("bookLibraryCover", ["id": String(id.dropFirst(8))]) }
        if let cover {
            do {
                let sent: Cover = try await Helper.call(cover.action, cover.fields, timeout: 40)
                return sent.image.flatMap { Data(base64Encoded: $0) }.map(Asked.picture) ?? .nothing
            } catch Helper.Failure.noAnswer {
                return .unanswered
            } catch {
                return .nothing
            }
        }
        guard let url = Self.url(id) else { return .nothing }
        guard let (data, response) = try? await session.data(from: url) else { return .unanswered }
        return (response as? HTTPURLResponse)?.statusCode == 200 ? .picture(data) : .nothing
    }

    /// "wide:" before an ID asks for a backdrop's size, and "small:" for the size of a poster on Connect's wall.
    static func url(_ id: String) -> URL? {
        let wide = id.hasPrefix("wide:"), small = id.hasPrefix("small:")
        let id = wide ? String(id.dropFirst(5)) : small ? String(id.dropFirst(6)) : id
        guard let colon = id.firstIndex(of: ":") else { return nil }
        let name = id[id.index(after: colon)...]
        // The leading slash keeps a path from becoming part of the site's name.
        let isPath = name.wholeMatch(of: /(\/[A-Za-z0-9_\-]+)+\.(jpg|png)/) != nil
        return switch id[..<colon] {
        case "tmdb" where isPath: URL(string: "https://image.tmdb.org/t/p/\(wide ? "w1280" : small ? "w185" : "w500")\(name)")
        case "tvdb" where isPath: URL(string: "https://artworks.thetvdb.com\(name)")
        case "openlibrary" where name.allSatisfy(\.isNumber): URL(string: "https://covers.openlibrary.org/b/id/\(name)-L.jpg?default=false")
        // Hardcover's own picture folders, as the helper allows them; a name's %-escapes stay as they are.
        case "hardcover" where name.wholeMatch(of: /\/(edition|editions|external_data|book_mappings|books?)\/\d{1,12}\/[\w.%\-]{1,200}\.(jpg|jpeg|png|webp)/) != nil:
            URL(string: "https://assets.hardcover.app\(name)")
        default: nil
        }
    }
}

/// A poster or cover that takes the width it is given, or a stand-in when there isn't one.
struct Artwork: View {
    let id: String?
    let title: String
    let symbol: String
    /// 2:3 for posters, 1 for a square audiobook cover.
    var aspect: CGFloat = 2.0 / 3
    var radius: CGFloat = 10

    private var image: UIImage? { id.flatMap { Pictures.shared.images[$0] } }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        Rectangle().fill(.quaternary)
            .aspectRatio(aspect, contentMode: .fit)
            .overlay {
                if let image {
                    // A cover that isn't the frame's shape shows whole, over a blurred copy of itself.
                    let fits = abs(image.size.width / image.size.height - aspect) <= 0.02
                    if !fits {
                        Image(uiImage: image).resizable().scaledToFill().blur(radius: 20, opaque: true).transition(.opacity)
                    }
                    Image(uiImage: image).resizable().aspectRatio(contentMode: fits ? .fill : .fit).transition(.opacity)
                } else {
                    GeometryReader { space in
                        VStack(spacing: 6) {
                            Image(systemName: symbol).font(.system(size: space.size.width * 0.2, weight: .light))
                            if space.size.width >= 90 {
                                Text(title).font(.system(size: space.size.width * 0.09, weight: .semibold, design: .serif))
                                    .multilineTextAlignment(.center).lineLimit(4)
                            }
                        }
                        .foregroundStyle(.secondary)
                        .padding(10)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .transition(.opacity)
                }
            }
            .clipShape(shape)
            .overlay { shape.strokeBorder(.primary.opacity(0.08), lineWidth: 0.5) }
            .animation(.easeOut(duration: 0.2), value: image != nil)
            .accessibilityHidden(true)
            .task(id: id) { if let id { await Pictures.shared.load(id) } }
    }
}
