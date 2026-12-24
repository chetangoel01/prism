import Foundation

/// Runs the iPhone app's Files on a Mac, in a folder of its own: the names downloads show under in Finder, and how the
/// Documents folder follows the downloads as they come, are replaced by packing, renamed or deleted in Finder, and go.
/// The app's own build settings, so it also checks Files.swift compiles as the app does:
///   xcrun swiftc -swift-version 6 -default-isolation MainActor -enable-upcoming-feature NonisolatedNonsendingByDefault \
///       -parse-as-library ios/MediaManager/Files.swift tests/finder-files.swift -o /tmp/finder-files && /tmp/finder-files
@main struct FinderFiles {
    nonisolated(unsafe) static var failed = 0

    static func check(_ name: String, _ passed: Bool, _ detail: @autoclosure () -> String = "") {
        if !passed { failed += 1 }
        let more = detail()
        print((passed ? "PASS " : "FAIL ") + name + (passed || more.isEmpty ? "" : " (\(more))"))
    }

    static func main() {
        let names: [(String, String, String, String)] = [
            ("movie", "Heat", "1995", "Heat (1995).mp4"),
            ("movie", "Mission: Impossible", "1996", "Mission - Impossible (1996).mp4"),
            ("movie", "Untitled Project", "", "Untitled Project.mp4"),
            ("movie", ".hidden/slashed", "2001", "hidden-slashed (2001).mp4"),
            ("episode", "Fishes", "The Bear · S2 E6", "The Bear - S02E06 - Fishes.mp4"),
            ("episode", "Pilot", "Show · With · Dots · S10 E112", "Show · With · Dots - S10E112 - Pilot.mp4"),
            ("episode", "Odd", "Something else", "Something else - Odd.mp4"),
            ("book", "Dune", "Frank Herbert", "Dune - Frank Herbert.m4b"),
            ("book", "Anonymous", "", "Anonymous.m4b"),
        ]
        for (kind, title, subtitle, expected) in names {
            let name = Files.name(kind: kind, title: title, subtitle: subtitle)
            check("\(kind) \"\(title)\" / \"\(subtitle)\" shows as \(expected)", name == expected, name)
        }
        let long = Files.name(kind: "movie", title: String(repeating: "é", count: 300), subtitle: "2020")
        check("A very long name fits in 255 bytes", long.utf8.count <= 240 && long.hasSuffix(".mp4"), "\(long.utf8.count) bytes")

        let manager = FileManager.default
        let root = manager.temporaryDirectory.appending(path: "finder-files-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: root) }
        let downloads = root.appending(path: "Downloaded"), documents = root.appending(path: "Documents")
        let record = downloads.appending(path: "files.json")
        try! manager.createDirectory(at: downloads, withIntermediateDirectories: true)
        func download(_ id: String, _ bytes: String) -> URL {
            let folder = downloads.appending(path: id)
            try! manager.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appending(path: "video.mp4")
            try! Data(bytes.utf8).write(to: file)
            return file
        }
        func listed() -> [String] { ((try? manager.contentsOfDirectory(atPath: documents.path)) ?? []).sorted() }
        func links(_ file: URL) -> Int { ((try? manager.attributesOfItem(atPath: file.path))?[.referenceCount] as? NSNumber)?.intValue ?? 0 }

        let heat = download("movie:949", "heat"), bear = download("episode:abc", "bear")
        var shown = [Files.Shown(id: "movie:949", file: heat, name: "Heat (1995).mp4"),
                     Files.Shown(id: "episode:abc", file: bear, name: "The Bear - S02E06 - Fishes.mp4")]
        var deleted = Files.show(shown, in: documents, record: record)
        check("Each download shows under its name", listed() == ["Heat (1995).mp4", "The Bear - S02E06 - Fishes.mp4"] && deleted.isEmpty,
              "\(listed()) \(deleted)")
        check("As the same file, taking no more room",
              Files.number(of: documents.appending(path: "Heat (1995).mp4")) == Files.number(of: heat) && links(heat) == 2, "\(links(heat)) links")
        check("Nothing else of the app's shows", !listed().contains("files.json"))
        func isLeftOut(_ item: URL) -> Bool {
            var item = item
            item.removeAllCachedResourceValues()
            return (try? item.resourceValues(forKeys: [.isExcludedFromBackupKey]))?.isExcludedFromBackup == true
        }
        check("Each is left out of backups, and so is the download's own file, the same file",
              isLeftOut(documents.appending(path: "Heat (1995).mp4")) && isLeftOut(heat) && isLeftOut(bear))
        check("Shown again, nothing changes", Files.show(shown, in: documents, record: record).isEmpty && listed().count == 2)

        // Packing writes a new file that takes the old one's place.
        let packed = heat.deletingLastPathComponent().appending(path: "packing.mp4")
        try! Data("heat, packed".utf8).write(to: packed)
        _ = try! manager.replaceItemAt(heat, withItemAt: packed)
        deleted = Files.show(shown, in: documents, record: record)
        let shownHeat = documents.appending(path: "Heat (1995).mp4")
        check("A download's file replaced by packing shows in its place, under the same name",
              deleted.isEmpty && (try? String(contentsOf: shownHeat, encoding: .utf8)) == "heat, packed"
              && Files.number(of: shownHeat) == Files.number(of: heat) && links(heat) == 2, "\(listed()) \(deleted)")
        check("And is left out of backups", isLeftOut(shownHeat) && isLeftOut(heat))

        // A file written anew, as packing writes one, comes without the mark until it is given it.
        let fresh = downloads.appending(path: "fresh.bin")
        try! Data("fresh".utf8).write(to: fresh)
        let unmarked = !isLeftOut(fresh)
        Files.leaveOutOfBackups(fresh)
        Files.leaveOutOfBackups(fresh)
        check("A new file is marked to be left out of backups, once", isLeftOut(fresh), "unmarked before: \(unmarked)")
        try! manager.removeItem(at: fresh)

        // The person renames one in Finder.
        try! manager.moveItem(at: documents.appending(path: "The Bear - S02E06 - Fishes.mp4"), to: documents.appending(path: "Bear.mp4"))
        deleted = Files.show(shown, in: documents, record: record)
        check("One renamed in Finder keeps its new name", deleted.isEmpty && listed() == ["Bear.mp4", "Heat (1995).mp4"], "\(listed())")

        // The person drops a file of their own in, with the name a new download would take.
        try! Data("mine".utf8).write(to: documents.appending(path: "Dune - Frank Herbert.m4b"))
        let dune = download("book:xyz", "dune")
        shown.append(Files.Shown(id: "book:xyz", file: dune, name: "Dune - Frank Herbert.m4b"))
        deleted = Files.show(shown, in: documents, record: record)
        check("A new one whose name is taken shows as \"… 2\"; the person's own file stays",
              listed() == ["Bear.mp4", "Dune - Frank Herbert 2.m4b", "Dune - Frank Herbert.m4b", "Heat (1995).mp4"]
              && (try? String(contentsOf: documents.appending(path: "Dune - Frank Herbert.m4b"), encoding: .utf8)) == "mine", "\(listed())")

        // The person deletes one in Finder.
        try! manager.removeItem(at: documents.appending(path: "Heat (1995).mp4"))
        deleted = Files.show(shown, in: documents, record: record)
        check("One deleted in Finder is said to be, and isn't put back", deleted == ["movie:949"] && !listed().contains("Heat (1995).mp4"),
              "\(deleted) \(listed())")
        deleted = Files.show(shown, in: documents, record: record)
        check("Nor the next time, while its download is still here", deleted == ["movie:949"] && !listed().contains("Heat (1995).mp4"))

        // The app removes that download, as Remove does, and then another in the app.
        try! manager.removeItem(at: heat.deletingLastPathComponent())
        shown.removeAll { $0.id == "movie:949" }
        deleted = Files.show(shown, in: documents, record: record)
        check("Once removed, it is forgotten", deleted.isEmpty)
        try! manager.removeItem(at: bear.deletingLastPathComponent())
        shown.removeAll { $0.id == "episode:abc" }
        deleted = Files.show(shown, in: documents, record: record)
        check("One removed in the app goes from Finder too, so its room comes back",
              deleted.isEmpty && listed() == ["Dune - Frank Herbert 2.m4b", "Dune - Frank Herbert.m4b"], "\(listed())")

        // Replaced while the app was closed, then the download removed before it opened again.
        let duneFile = dune
        let other = duneFile.deletingLastPathComponent().appending(path: "packing.mp4")
        try! Data("dune, packed".utf8).write(to: other)
        _ = try! manager.replaceItemAt(duneFile, withItemAt: other)
        try! manager.removeItem(at: duneFile.deletingLastPathComponent())
        deleted = Files.show([], in: documents, record: record)
        check("The old file of one replaced and then removed goes too", deleted.isEmpty && listed() == ["Dune - Frank Herbert.m4b"], "\(listed())")

        // A record lost, or a move to a new device: never taken for the person deleting downloads.
        let movie = download("movie:603", "the matrix"), show = download("episode:def", "fishes")
        let moved = [Files.Shown(id: "movie:603", file: movie, name: "The Matrix (1999).mp4"),
                     Files.Shown(id: "episode:def", file: show, name: "The Bear - S02E06 - Fishes.mp4")]
        _ = Files.show(moved, in: documents, record: record)
        let shownBefore = listed()
        try! manager.removeItem(at: record)
        deleted = Files.show(moved, in: documents, record: record)
        check("With its record lost, what is shown is taken up again, without a second name", deleted.isEmpty && listed() == shownBefore,
              "\(listed())")
        // A new device: each file in the folder a copy with a number of its own, and the record's numbers stale.
        for name in ["The Matrix (1999).mp4", "The Bear - S02E06 - Fishes.mp4"] {
            let shown = documents.appending(path: name), copy = try! Data(contentsOf: shown)
            try! manager.removeItem(at: shown)
            try! copy.write(to: shown)
        }
        var stale = try! JSONDecoder().decode([String: Files.Entry].self, from: Data(contentsOf: record))
        for id in stale.keys { stale[id]!.number &+= 1_000_003 }
        try! JSONEncoder().encode(stale).write(to: record)
        deleted = Files.show(moved, in: documents, record: record)
        check("On a new device, a copy where its link was is linked again, not taken for a deletion",
              deleted.isEmpty && listed() == shownBefore && links(movie) == 2 && links(show) == 2, "\(deleted) \(listed())")
        // Another file in the folder with the number a download's file had: not that file, as its size says.
        let mine = documents.appending(path: "Mine.mp4")
        try! Data("a file of the person's own, longer".utf8).write(to: mine)
        var record2 = try! JSONDecoder().decode([String: Files.Entry].self, from: Data(contentsOf: record))
        record2["movie:gone"] = Files.Entry(name: "Gone (2001).mp4", number: Files.number(of: mine)!, size: 4)
        try! JSONEncoder().encode(record2).write(to: record)
        deleted = Files.show(moved, in: documents, record: record)
        check("A file with the number a removed download's file had, but not its size, is left alone",
              deleted.isEmpty && manager.fileExists(atPath: mine.path), "\(listed())")
        // The person's own file under a download's name, in place of its link: left, and the download shown anew.
        try! manager.removeItem(at: documents.appending(path: "The Matrix (1999).mp4"))
        try! Data("not the matrix at all".utf8).write(to: documents.appending(path: "The Matrix (1999).mp4"))
        deleted = Files.show(moved, in: documents, record: record)
        check("A file of the person's own in a link's place is left, and the download is shown under another name",
              deleted.isEmpty && listed().contains("The Matrix (1999) 2.mp4")
              && (try? String(contentsOf: documents.appending(path: "The Matrix (1999).mp4"), encoding: .utf8)) == "not the matrix at all",
              "\(deleted) \(listed())")
        // A folder the person made, with the name a new download would take.
        try! manager.createDirectory(at: documents.appending(path: "Heat (1995).mp4"), withIntermediateDirectories: true)
        let heat2 = download("movie:949", "heat again")
        deleted = Files.show(moved + [Files.Shown(id: "movie:949", file: heat2, name: "Heat (1995).mp4")], in: documents, record: record)
        var isFolder: ObjCBool = false
        check("A folder of the person's own is never taken for a place to put one",
              manager.fileExists(atPath: documents.appending(path: "Heat (1995).mp4").path, isDirectory: &isFolder) && isFolder.boolValue
              && listed().contains("Heat (1995) 2.mp4"), "\(listed())")
        // The folder can't be listed: nothing in it is known, so nothing is taken for deleted, and the record stays.
        let kept = try! Data(contentsOf: record), there = listed()
        try! manager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: documents.path)
        deleted = Files.show(moved + [Files.Shown(id: "movie:949", file: heat2, name: "Heat (1995).mp4")], in: documents, record: record)
        try! manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: documents.path)
        check("A folder that can't be listed is left as it is, and nothing in it is taken for deleted",
              deleted.isEmpty && (try? Data(contentsOf: record)) == kept && listed() == there, "\(deleted) \(listed())")

        print(failed == 0 ? "All passed" : "\(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
}
