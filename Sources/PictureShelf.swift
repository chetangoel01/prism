import CryptoKit
import Foundation
import Synchronization

/// Every poster, backdrop and cover this device has shown, kept on disk as its site or the server sent it, so a picture
/// shows at once after a restart, and without the server or the internet. Pictures can all be read again, so they live
/// in Caches, which the system may clear when it needs the space, and the ones shown longest ago go once the shelf
/// holds more than `largest`. Each app's Pictures decides when one is read again. Shared by the Mac, iPhone and iPad.
nonisolated enum PictureShelf {
    /// A picture as it was kept, and how long ago it was last read from its source or, for one that never changes,
    /// last shown.
    struct Kept: Sendable {
        let data: Data
        let age: TimeInterval
    }

    static let folder: URL = {
        #if os(macOS)
        // Beside the stand-in's state under tests, as Remembered, so a preview never reads what the app keeps.
        let environment = ProcessInfo.processInfo.environment
        guard environment["MEDIA_MANAGER_SSH"] != nil else {
            return URL.cachesDirectory.appending(path: "\(AppID.name)/Pictures", directoryHint: .isDirectory)
        }
        let beside = environment["MEDIA_MANAGER_FIXTURE_STATE"].map { URL(filePath: $0).deletingLastPathComponent() }
        return (beside ?? .temporaryDirectory).appending(path: "media-manager-pictures", directoryHint: .isDirectory)
        #else
        return URL.cachesDirectory.appending(path: "Pictures", directoryHint: .isDirectory)
        #endif
    }()

    /// About 4,000 posters, or 1,500 backdrops, or 150 of the full-size ones a page across a window shows.
    static let largest = 400 << 20
    /// Bytes kept since the shelf was last tidied.
    private static let written = Mutex(0)

    /// One file per picture, named for its ID, which can hold a path.
    private static func file(_ id: String) -> URL {
        folder.appending(path: SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined())
    }

    /// The picture kept under this ID, read off the main thread.
    @concurrent static func kept(_ id: String) async -> Kept? {
        let file = file(id)
        guard let data = try? Data(contentsOf: file), !data.isEmpty else { return nil }
        let changed = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return Kept(data: data, age: Date.now.timeIntervalSince(changed ?? .distantPast))
    }

    /// Whether a picture is kept under this ID, without reading it.
    @concurrent static func has(_ id: String) async -> Bool {
        FileManager.default.fileExists(atPath: file(id).path(percentEncoded: false))
    }

    /// Keeps a picture as its source sent it, in place of what was kept under its ID.
    @concurrent static func keep(_ data: Data, as id: String) async {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard (try? data.write(to: file(id), options: .atomic)) != nil else { return }
        let due = written.withLock { bytes in
            bytes += data.count
            guard bytes > 40 << 20 else { return false }
            bytes = 0
            return true
        }
        if due { await tidy() }
    }

    /// Marks a kept picture as read again or shown now, so it is the last to go and isn't read again for a while.
    @concurrent static func touch(_ id: String) async {
        try? FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: file(id).path(percentEncoded: false))
    }

    /// Brings the shelf down to three quarters of `largest` once it holds more, taking the pictures shown longest ago
    /// first, and full-size ones before any others: a smaller copy shows in their place, and one takes the room of 30
    /// posters. At launch, and after every 40 MB kept.
    @concurrent static func tidy() async {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .totalFileAllocatedSizeKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))
        else { return }
        let kept = files.compactMap { file -> (file: URL, shown: Date, size: Int)? in
            guard let values = try? file.resourceValues(forKeys: keys) else { return nil }
            return (file, values.contentModificationDate ?? .distantPast, values.totalFileAllocatedSize ?? 0)
        }
        var total = kept.reduce(0) { $0 + $1.size }
        guard total > largest else { return }
        let order = { (picture: (file: URL, shown: Date, size: Int)) in (picture.size > 1 << 20 ? 0 : 1, picture.shown) }
        for picture in kept.sorted(by: { order($0) < order($1) }) {
            guard total > largest / 4 * 3 else { break }
            try? FileManager.default.removeItem(at: picture.file)
            total -= picture.size
        }
    }
}
