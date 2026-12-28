import ImageIO
import SwiftUI

#if os(macOS)
typealias PlatformImage = NSImage
#else
typealias PlatformImage = UIImage
#endif

extension Image {
    init(platform image: PlatformImage) {
        #if os(macOS)
        self.init(nsImage: image)
        #else
        self.init(uiImage: image)
        #endif
    }
}

/// Loads posters and covers, and keeps each on this device (PictureShelf), so they show at once after a restart. Each ID
/// names one of the sites below, a book download or a library book, so nothing the server sends can point the app
/// anywhere else. Shared by all the apps.
final class Pictures {
    static let shared = Pictures()

    /// One picture, watched by itself: as it comes, only the views that show it are drawn again, not every poster there is.
    @Observable fileprivate final class Slot { var image: PlatformImage? }

    private struct Cover: Decodable { let image: String? }

    /// A cover the server sent is read again, quietly, the first time it shows after it has been kept this long.
    private static let freshFor: TimeInterval = 24 * 3600

    private var slots: [String: Slot] = [:]
    private var loading: [String: Task<Void, Never>] = [:]
    /// Pictures on their way to the shelf ahead of showing (`prefetch`).
    private var prefetching: [String: Task<Void, Never>] = [:]
    /// Pictures not on show because their source didn't answer, to ask for again (`retry`).
    private var missed: Set<String> = []
    private var retried = Date.distantPast
    private let session: URLSession = {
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

    /// The picture under this ID, once `load` has brought it. A view that asks is drawn again when it comes.
    subscript(id: String) -> PlatformImage? { slot(id).image }

    private func slot(_ id: String) -> Slot {
        if let slot = slots[id] { return slot }
        let slot = Slot()
        slots[id] = slot
        return slot
    }

    /// What this device kept shows at once. A site's picture never changes under its name (a new poster is a new name),
    /// so it is read only once; a cover the server sent can change there, so one kept over a day is then read again,
    /// quietly, and replaced if it changed. Offline, or when the server doesn't answer, the kept one stays. A load
    /// carries on when the view that asked goes away, and a second view asking for the same picture waits for it.
    /// Otherwise a cancelled load could leave the next view without its picture.
    func load(_ id: String) async {
        guard self[id] == nil else { return }
        let task = loading[id] ?? Task {
            defer { loading[id] = nil }
            // One already on its way to the shelf is waited for, rather than asked for twice.
            if let coming = prefetching[id] { await coming.value }
            let kept = await PictureShelf.kept(id)
            var shown: PlatformImage?
            if let kept { shown = await Self.unpacked(kept.data) }
            if let shown {
                // Kept on this device, it shows at once without fading in, as if it had been there all along: a page
                // opening on a backdrop on the shelf has it in place as it slides in.
                var still = Transaction()
                still.disablesAnimations = true
                withTransaction(still) { slot(id).image = shown }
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
                if self[id] == nil { missed.insert(id) }
                return
            }
            if data == kept?.data { return await PictureShelf.touch(id) }
            guard let image = await Self.unpacked(data) else { return }
            slot(id).image = image
            await PictureShelf.keep(data, as: id)
        }
        loading[id] = task
        await task.value
    }

    /// Puts a picture on this device's shelf ahead of its showing, without unpacking it, so it shows at once when
    /// scrolled to: the rest of a screen's pictures (Screens). Nothing for one kept, on show or on its way.
    func prefetch(_ id: String) async {
        guard self[id] == nil, loading[id] == nil, prefetching[id] == nil, !(await PictureShelf.has(id)) else { return }
        let task = Task {
            defer { prefetching[id] = nil }
            guard case .picture(let data) = await ask(id) else { return }
            await PictureShelf.keep(data, as: id)
        }
        prefetching[id] = task
        await task.value
    }

    /// A big picture as large as its site has it, for one across a window (LargestImage): its usual 1,280 pixels, stretched
    /// over a MacBook's 3,000, look soft. The caller holds it, as one takes 20 MB unpacked, and only its file is kept
    /// here. Nil when there is no larger one, and over a mobile connection or in Low Data Mode, where the smaller does.
    func largest(_ id: String) async -> PlatformImage? {
        let id = "largest:" + id
        guard Self.url(id) != nil else { return nil }
        if let coming = prefetching[id] { await coming.value }
        if let kept = await PictureShelf.kept(id) {
            if kept.age >= Self.freshFor { await PictureShelf.touch(id) }
            return await Self.unpacked(kept.data, across: Self.widest)
        }
        guard case .picture(let data) = await ask(id) else { return nil }
        await PictureShelf.keep(data, as: id)
        return await Self.unpacked(data, across: Self.widest)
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

    /// A poster kept with a download, so it shows without the server or the internet.
    func keep(_ image: PlatformImage, as id: String) {
        if self[id] == nil { slot(id).image = image }
    }

    /// Whether the picture under this ID can change: a cover the server sends, from a book download or the library.
    private static func changes(_ id: String) -> Bool { id.hasPrefix("download:") || id.hasPrefix("library:") }

    /// The most pixels across that a picture here can need: this device's widest screen's, or a 4K picture's.
    private static var widest: Int {
        #if os(macOS)
        let across = NSScreen.screens.map { $0.frame.width * $0.backingScaleFactor }.max()
        #else
        // A phone's screen is measured upright, a TV's lying down.
        let across = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen.nativeBounds }
            .map { max($0.width, $0.height) }.max()
        #endif
        return Int(min(across ?? 3840, 3840))
    }

    /// Unpacked off the main thread, so a page scrolls while its pictures arrive.
    @concurrent private static func unpacked(_ data: Data) async -> sending PlatformImage? {
        #if os(macOS)
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              image.width > 1 else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        #else
        guard let image = UIImage(data: data), image.size.width > 1 else { return nil }
        return await image.byPreparingForDisplay() ?? image
        #endif
    }

    /// Unpacked no more than `across` pixels wide. Nil for one no wider than the usual, which is on show already.
    @concurrent private static func unpacked(_ data: Data, across: Int) async -> sending PlatformImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = facts[kCGImagePropertyPixelWidth] as? Int, width > 1280,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceShouldCacheImmediately: true,
                  kCGImageSourceThumbnailMaxPixelSize: min(width, across),
              ] as CFDictionary) else { return nil }
        #if os(macOS)
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        #else
        return UIImage(cgImage: image)
        #endif
    }

    /// What came of asking a picture's source: the picture, an answer without one (no cover, or none at that name), or
    /// no answer at all, which is asked again later.
    private enum Asked { case picture(Data), nothing, unanswered }

    private func ask(_ id: String) async -> Asked {
        var cover: (action: String, fields: [String: Any])?
        if id.hasPrefix("download:") { cover = ("bookCover", ["hash": String(id.dropFirst(9))]) }
        if id.hasPrefix("library:") { cover = ("bookLibraryCover", ["id": String(id.dropFirst(8))]) }
        // A home video's, which Jellyfin made: at one size whatever size was asked for.
        if let video = id.firstMatch(of: /^(?:wide:|largest:|small:)?video:([0-9a-f]{32})$/) {
            cover = ("videoPicture", ["id": String(video.1)])
        }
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
        var request = URLRequest(url: url)
        // A few megabytes each, for a picture that shows without them.
        if id.hasPrefix("largest:") { (request.allowsExpensiveNetworkAccess, request.allowsConstrainedNetworkAccess) = (false, false) }
        guard let (data, response) = try? await session.data(for: request) else { return .unanswered }
        return (response as? HTTPURLResponse)?.statusCode == 200 ? .picture(data) : .nothing
    }

    /// "wide:" before an ID asks for a backdrop's size, "largest:" for the most its site has, when that is more, and
    /// "small:" for the size of a poster on Connect's wall.
    static func url(_ id: String) -> URL? {
        let sizes = ["wide:": "w1280", "largest:": "original", "small:": "w185"]
        let asked = sizes.first { id.hasPrefix($0.key) }
        let id = String(id.dropFirst(asked?.key.count ?? 0))
        guard let colon = id.firstIndex(of: ":") else { return nil }
        let site = id[..<colon], name = id[id.index(after: colon)...]
        // The leading slash keeps a path from becoming part of the site's name.
        let isPath = name.wholeMatch(of: /(\/[A-Za-z0-9_\-]+)+\.(jpg|png)/) != nil
        #if os(macOS)
        let poster = "w342"
        #else
        let poster = "w500"
        #endif
        // The others send one size, whatever is asked.
        guard asked?.key != "largest:" || site == "tmdb" else { return nil }
        return switch site {
        case "tmdb" where isPath: URL(string: "https://image.tmdb.org/t/p/\(asked?.value ?? poster)\(name)")
        case "tvdb" where isPath: URL(string: "https://artworks.thetvdb.com\(name)")
        case "openlibrary" where name.allSatisfy(\.isNumber): URL(string: "https://covers.openlibrary.org/b/id/\(name)-L.jpg?default=false")
        // Hardcover's own picture folders, as the helper allows them; a name's %-escapes stay as they are.
        case "hardcover" where name.wholeMatch(of: /\/(edition|editions|external_data|book_mappings|books?)\/\d{1,12}\/[\w.%\-]{1,200}\.(jpg|jpeg|png|webp)/) != nil:
            URL(string: "https://assets.hardcover.app\(name)")
        default: nil
        }
    }
}

/// A big picture at its largest, laid over the smaller copy once it has come. Its site's ID, without "wide:". Nothing for
/// the sites that send one size.
struct LargestImage: View {
    let id: String?
    @State private var loaded: (id: String, image: PlatformImage)?

    init(id: String?) { self.id = id }

    var body: some View {
        Color.clear
            .overlay {
                if let loaded, loaded.id == id { Image(platform: loaded.image).resizable().scaledToFill().transition(.opacity) }
            }
            .clipped()
            .animation(Motion.appear, value: loaded?.id)
            .accessibilityHidden(true)
            .task(id: id) {
                guard let id, loaded?.id != id else { return }
                // The smaller one first: it comes in a tenth of the time.
                await Pictures.shared.load("wide:" + id)
                guard let image = await Pictures.shared.largest(id), !Task.isCancelled else { return }
                loaded = (id, image)
            }
    }
}
