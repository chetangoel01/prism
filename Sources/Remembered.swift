import Foundation

/// The last good reply to the calls the screens open with, kept on the device: the server's parts, the library, the
/// books, each show's episodes and each episode's own page (`episode`), each title's ratings and cast (`about`), each ebook's read-along times and each book's
/// description and chapters (`bookAbout`). The screens show them at once, before the server has answered, and offline
/// Helper.call answers with them. The downloads list and the services aren't kept: an old one would mislead. Pictures,
/// book covers too, are kept by PictureShelf.
nonisolated enum Remembered {
    #if os(macOS)
    /// Beside the stand-in's state under tests, so a preview never reads or changes what the app keeps.
    private static let root: URL = {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MEDIA_MANAGER_SSH"] != nil else {
            return .applicationSupportDirectory.appending(path: AppID.name)
        }
        let beside = environment["MEDIA_MANAGER_FIXTURE_STATE"].map { URL(filePath: $0).deletingLastPathComponent() }
        return (beside ?? .temporaryDirectory).appending(path: "media-manager-remembered")
    }()
    private static let folder = root.appending(path: "Remembered")
    /// Where book covers were kept until Dec 8, 2026, now PictureShelf's.
    private static let covers = root.appending(path: "Covers")
    #else
    #if os(tvOS)
    /// tvOS lets an app keep files only among its caches, which the system can clear: the replies are read again then.
    private static let folder = URL.cachesDirectory.appending(path: "Remembered")
    #else
    private static let folder = URL.applicationSupportDirectory.appending(path: "Remembered")
    #endif
    private static let covers = URL.cachesDirectory.appending(path: "Covers")
    #endif

    /// The file a call's reply is kept in, or nil for a call whose reply isn't kept.
    private static func file(_ action: String, _ fields: [String: Any]) -> URL? {
        let id = ["type", "tvdb", "hash", "id"].compactMap { fields[$0].map { "\($0)" } }.joined(separator: "-")
        guard id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else { return nil }
        return switch action {
        case "library", "bookLibrary", "serverInfo": folder.appending(path: "\(action).json")
        case "episodes" where !id.isEmpty, "episode" where !id.isEmpty, "about" where !id.isEmpty, "readAlong" where !id.isEmpty,
             "bookAbout" where !id.isEmpty:
            folder.appending(path: "\(action)-\(id).json")
        default: nil
        }
    }

    /// Everything kept, when this device's key goes: the server it connects to next may be another.
    static func forgetAll() { try? FileManager.default.removeItem(at: folder) }

    /// The covers kept before PictureShelf, which nothing reads now.
    static func forgetCovers() { try? FileManager.default.removeItem(at: covers) }

    static func keep(_ reply: Data, _ action: String, _ fields: [String: Any]) {
        guard let file = file(action, fields) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? reply.write(to: file, options: .atomic)
    }

    /// The reply last kept for this call, as the server sent it.
    static func reply(_ action: String, _ fields: [String: Any] = [:]) -> Data? {
        file(action, fields).flatMap { try? Data(contentsOf: $0) }
    }

    static func value<Value: Decodable>(_ action: String, _ fields: [String: Any] = [:]) -> Value? {
        reply(action, fields).flatMap { try? Helper.decode($0) }
    }

    /// How long ago this call's reply was kept, or nil when none is.
    static func age(_ action: String, _ fields: [String: Any] = [:]) -> TimeInterval? {
        guard let file = file(action, fields),
              let kept = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { return nil }
        return Date.now.timeIntervalSince(kept)
    }
}
