import Foundation

/// Runs Automatic's rule (Sources/AutomaticQuality.swift) on made-up links, on a Mac, as the players do: the stream
/// fills up to 50 seconds ahead, is read every 3 seconds at first and while the picture waits and every 30 after that,
/// and each change starts a new stream, which the server takes 3 seconds to begin. Of each link it says how often the
/// stream changed and how long the picture stood still. The app's own build settings:
///   xcrun swiftc -swift-version 6 -default-isolation MainActor -enable-upcoming-feature NonisolatedNonsendingByDefault \
///       -parse-as-library Sources/AutomaticQuality.swift tests/automatic-quality.swift -o /tmp/automatic-quality && /tmp/automatic-quality
@main struct AutomaticQualityTest {
    static var failed = 0

    static func check(_ name: String, _ passed: Bool, _ detail: String) {
        if !passed { failed += 1 }
        print("\(passed ? "PASS" : "FAIL") \(name) (\(detail))")
    }

    /// When the stream changed, in seconds, and to what (0 for the original); and how long the picture stood still.
    struct Film {
        var changes: [(at: Double, cap: Int)] = []
        var still = 0.0
        var words: String {
            let list = changes.prefix(6).map { change in
                "\(Int(change.at)) s: " + (change.cap == 0 ? "original" : String(format: "%.1f", Double(change.cap) / 1_000_000))
            }
            return "\(changes.count) changes, still \(Int(still)) s" + (list.isEmpty ? "" : "; \(list.joined(separator: ", "))")
        }
        /// The least time between two changes.
        var gap: Double { zip(changes, changes.dropFirst()).map { $1.at - $0.at }.min() ?? .infinity }
    }

    /// Plays a 40 Mbps film for some minutes on a link of `speed` Mbps at each second, from a stream asked for with `cap`.
    /// The reading follows the link as an average over some 15 seconds, as Apple's does.
    static func play(minutes: Double, from cap: Int, on speed: (Double) -> Double) -> Film {
        let (full, tick) = (40_000_000, 0.1)
        var (rule, film, cap) = (AutomaticQuality(), Film(), cap)
        var (bitrate, ahead, waits) = (cap == 0 ? full : min(cap, full), 0.0, true)
        var (fetched, average, readings, next, begins) = (0.0, 0.0, 0, 3.0, 3.0)
        for step in 0..<Int(minutes * 60 / tick) {
            let time = Double(step) * tick, now = speed(time) * 1_000_000
            if time >= begins, ahead < 50 {
                ahead += now * tick / Double(bitrate)
                average = fetched == 0 ? now : average + (now - average) * tick / 15
                fetched += now * tick / 8
            }
            if waits {
                film.still += tick
                if ahead >= 2 { waits = false }
            } else {
                ahead -= tick
                if ahead <= 0 { (ahead, waits) = (0, true) }
            }
            guard time >= next else { continue }
            readings += 1
            next = time + (readings < 10 || waits ? 3 : 30)
            guard fetched > 4_000_000, let target = rule.step(.init(speed: average, ahead: ahead), bitrate: bitrate, full: full,
                                                              cap: cap, at: Date(timeIntervalSince1970: time)) else { continue }
            film.changes.append((time, target))
            (cap, bitrate) = (target, target == 0 ? full : min(target, full))
            (ahead, waits, fetched, readings, next, begins) = (0, true, 0, 0, time + 3, time + 3)
        }
        return film
    }

    static func main() {
        let away = 12_000_000
        var film = play(minutes: 60, from: 0) { _ in 300 }
        check("At home the original stays", film.changes.isEmpty, film.words)

        film = play(minutes: 60, from: away) { _ in 20 }
        check("A steady 20 Mbps keeps the 12 it started with", film.changes.isEmpty, film.words)

        film = play(minutes: 60, from: away) { _ in 100 }
        check("A fast link goes up to the original, once, within 15 seconds",
              film.changes.count == 1 && film.changes[0].cap == 0 && film.changes[0].at < 15, film.words)

        film = play(minutes: 20, from: 0) { (300..<320).contains($0) ? 5 : 60 }
        check("A dip of 20 seconds is ridden out", film.changes.isEmpty && film.still < 6, film.words)

        film = play(minutes: 40, from: 0) { $0 < 120 ? 60 : $0 < 600 ? 5 : $0 < 1200 ? 1.6 : 60 }
        let first = film.changes.last { $0.at < 600 }?.cap ?? 0, second = film.changes.last { $0.at < 1200 }?.cap ?? 0
        check("It goes down, down again as the link gets worse, and back up to the original",
              (1..<4_000_000).contains(first) && (1..<1_600_000).contains(second) && film.changes.last?.cap == 0
                  && film.changes.count < 8, film.words)

        film = play(minutes: 60, from: 2_800_000) { $0.truncatingRemainder(dividingBy: 300) >= 297 ? 60 : 4 }
        check("One burst on a slow link changes nothing", film.changes.isEmpty, film.words)

        film = play(minutes: 60, from: away) { $0.truncatingRemainder(dividingBy: 50) < 30 ? 20 : 2 }
        check("A link that comes and goes every minute changes the stream a few times an hour", film.changes.count < 10, film.words)
        check("No two changes within 10 seconds", film.gap > 10, "\(film.gap) s")

        film = play(minutes: 20, from: away) { _ in 1.2 }
        check("A link slower than the slowest stream is asked for that one once", film.changes.map(\.cap) == [1_000_000], film.words)

        print(failed == 0 ? "All passed" : "\(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
}
