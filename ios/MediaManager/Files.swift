import Foundation

/// The downloads as files under their own names, in the app's Documents folder, which Finder shows when this iPhone or
/// iPad is connected to a Mac by cable (the device in Finder's sidebar, then Files, then Prism), so a movie, an episode
/// or an audiobook can be copied off it there. Each is a hard link to the download's own file: it takes no more room,
/// and nothing else of the app's shows. A file the person deletes there takes its download off this phone, as Remove
/// does, so its room comes back; one they rename keeps its new name; one they drop in is left as it is. Plain
/// Foundation, so tests/finder-files.swift runs it on a Mac.
nonisolated enum Files {
    /// A download as it shows: its key in Downloaded, its file, and the name it shows under.
    struct Shown: Sendable {
        let id: String
        let file: URL
        let name: String
    }

    /// What was put in the folder for a download, kept so that a file gone from it is known to be the person's doing:
    /// the name it has there, the file's number on its disk, which a hard link shares with the file it links, and its
    /// size, so a file another device gave the same number isn't taken for it (nil in a record from before Dec 18).
    struct Entry: Codable, Equatable, Sendable {
        var name: String
        var number: UInt64
        var size: Int64? = nil
    }

    /// The name a download shows under, as a media library names its files: "Heat (1995).mp4",
    /// "The Bear - S02E06 - Fishes.mp4", "Dune - Frank Herbert.m4b". `subtitle` is the helper's: a movie's year, an
    /// episode's "<show> · S2 E6", a book's author.
    static func name(kind: String, title: String, subtitle: String) -> String {
        let cleaned = clean(title), subtitle = clean(subtitle)
        let title = cleaned.isEmpty ? "Untitled" : cleaned
        switch kind {
        case "episode":
            let parts = subtitle.components(separatedBy: " · ")
            let show = parts.count > 1 ? parts.dropLast().joined(separator: " · ") : ""
            if let code = parts.last?.wholeMatch(of: /S(\d+) E(\d+)/) {
                let padded = { (digits: Substring) -> String in digits.count < 2 ? "0\(digits)" : String(digits) }
                return file([show, "S\(padded(code.1))E\(padded(code.2))", title], "mp4")
            }
            return file([subtitle, title], "mp4")
        case "book":
            return file([title, subtitle], "m4b")
        default:
            return file([subtitle.wholeMatch(of: /\d{4}/) != nil ? "\(title) (\(subtitle))" : title], "mp4")
        }
    }

    /// Brings `folder` in line with the downloads: a file for each new one, a new link where a download's file was
    /// replaced (packing its subtitles writes a new file), and none for one removed in the app, so its room comes back.
    /// Returns the downloads whose file the person deleted from the folder; they aren't shown again. A download is only
    /// said to be deleted when nothing in the folder is its file, was its file, or has its name: where a move to another
    /// device leaves a copy instead of a link, the copy is linked again, never taken for a deletion; with the record
    /// lost, what is there as its file is taken up again.
    static func show(_ downloads: [Shown], in folder: URL, record: URL) -> [String] {
        let manager = FileManager.default
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let before = (try? JSONDecoder().decode([String: Entry].self, from: Data(contentsOf: record))) ?? [:]
        // The files in the folder now, by number: a renamed one is found under its new name. A folder that can't be
        // listed is left as it is, with the record: nothing in it is known, so nothing is new, replaced or deleted.
        guard let listed = try? manager.contentsOfDirectory(atPath: folder.path) else { return [] }
        var present: [UInt64: String] = [:]
        for name in listed {
            if let number = Self.number(of: folder.appending(path: name)) { present[number] = name }
        }
        var taken = Set(listed)     // A folder's name too: a new file never takes the place of anything there.
        var after: [String: Entry] = [:]
        var deleted: [String] = []
        /// The file in the folder that was the download's when it was recorded: its number, and its size then.
        func was(_ shown: Entry) -> String? {
            guard let name = present[shown.number] else { return nil }
            return shown.size == nil || Self.size(of: folder.appending(path: name)) == shown.size ? name : nil
        }
        /// Its file under `name`, in place of what is there.
        func relink(_ download: Shown, as name: String, number: UInt64) {
            try? manager.removeItem(at: folder.appending(path: name))
            if link(download.file, at: folder.appending(path: name)) {
                taken.insert(name)
                after[download.id] = Entry(name: name, number: number, size: Self.size(of: download.file))
            }     // Else it is shown as a new one next time.
        }
        for download in downloads {
            guard let number = Self.number(of: download.file) else { continue }
            // In the folder as this very file, under any name: as it was, renamed, or shown before the record was kept.
            if let name = present[number] {
                after[download.id] = Entry(name: name, number: number, size: Self.size(of: download.file))
                continue
            }
            let shown = before[download.id]
            if let shown, let name = was(shown) {
                relink(download, as: name, number: number)     // Its file was replaced: the new one, under the same name.
            } else if let shown, isCopy(folder.appending(path: shown.name), of: download.file) {
                relink(download, as: shown.name, number: number)     // A copy where its link was, as a new device can leave.
            } else if let shown, !manager.fileExists(atPath: folder.appending(path: shown.name).path) {
                after[download.id] = shown     // Kept, so it isn't put back while the download is still here.
                deleted.append(download.id)
            } else {
                // New, or a file of the person's own in its place, which is left as it is.
                relink(download, as: unique(download.name, besides: taken), number: number)
            }
        }
        // A download removed in the app, or replaced while the app was closed: the old file goes from the folder too.
        for (id, shown) in before where after[id] == nil {
            if let name = was(shown) { try? manager.removeItem(at: folder.appending(path: name)) }
        }
        if after != before {
            try? JSONEncoder().encode(after).write(to: record, options: .atomic)
        }
        return deleted
    }

    /// A file the size of the download's where its link was: a copy of it, not the person's own file.
    private static func isCopy(_ shown: URL, of file: URL) -> Bool {
        guard number(of: shown) != nil, let length = Self.size(of: shown) else { return false }
        return length == Self.size(of: file)
    }

    private static func size(of file: URL) -> Int64? {
        ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.int64Value
    }

    /// The file's number on its disk; nil for a folder or a file that isn't there.
    static func number(of file: URL) -> UInt64? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
              attributes[.type] as? FileAttributeType == .typeRegular else { return nil }
        return (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? attributes[.systemFileNumber] as? UInt64
    }

    /// Marks a file or a folder (and so all in it) to be left out of every backup of the device, iCloud's and a
    /// computer's, where it isn't marked already. Downloads are many gigabytes, and they come again from the server.
    static func leaveOutOfBackups(_ item: URL) {
        var item = item
        item.removeAllCachedResourceValues()
        guard (try? item.resourceValues(forKeys: [.isExcludedFromBackupKey]))?.isExcludedFromBackup != true else { return }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? item.setResourceValues(values)
    }

    private static func link(_ file: URL, at shown: URL) -> Bool {
        guard (try? FileManager.default.linkItem(at: file, to: shown)) != nil else { return false }
        leaveOutOfBackups(shown)     // As the download is: the same file.
        return true
    }

    /// "Heat (1995).mp4", or "Heat (1995) 2.mp4" where a file has that name already.
    private static func unique(_ name: String, besides taken: Set<String>) -> String {
        let base = (name as NSString).deletingPathExtension, suffix = (name as NSString).pathExtension
        var candidate = name, count = 1
        while taken.contains(candidate) {
            count += 1
            candidate = "\(base) \(count).\(suffix)"
        }
        return candidate
    }

    private static func file(_ parts: [String], _ suffix: String) -> String {
        let name = parts.filter { !$0.isEmpty }.joined(separator: " - ")
        // Room for " 2" and the suffix within the 255 bytes a name can have.
        var short = name
        while short.utf8.count > 230 { short.removeLast() }
        return short.trimmingCharacters(in: .whitespaces) + "." + suffix
    }

    /// Without what a file's name can't have: "Mission: Impossible" as "Mission - Impossible", a slash as a dash, and no
    /// dot first, which would hide it.
    private static func clean(_ words: String) -> String {
        var words = words.replacing(": ", with: " - ").replacing(":", with: "-").replacing("/", with: "-")
        words = String(words.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.map(Character.init))
        words = words.trimmingCharacters(in: .whitespaces)
        while words.hasPrefix(".") { words.removeFirst() }
        return words.trimmingCharacters(in: .whitespaces)
    }
}
