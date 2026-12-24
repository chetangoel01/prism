import AVFoundation

/// Quality on Automatic, by one rule on the Mac, the iPhone and the iPad, for as long as the movie plays. The stream that
/// suits a link is the original when the link carries it with a fifth to spare, else one at 70% of the link's speed, up
/// to 12 Mbps. A stream the link can't carry is swapped before what it has fetched runs out; a better one only when it
/// is much better. (A new stream reads slow for its first seconds, while Jellyfin starts it, so stepping down waits for
/// the link to fall below the stream itself: a new stream can't be stepped straight back down.)
struct AutomaticQuality {
    /// The link as the stream playing finds it: its speed, in bits a second, and the seconds fetched past now.
    struct Link {
        let speed, ahead: Double

        init(speed: Double, ahead: Double) { (self.speed, self.ahead) = (speed, ahead) }

        /// Nothing until a few megabytes have come: before that, the reading is the playlist's, which is tiny.
        /// Apple's reading follows a change in the link within a minute (from 3 to 26 Mbps, measured Dec 5).
        init?(of item: AVPlayerItem) async {
            guard let event = await item.accessLog?.events.last, event.numberOfBytesTransferred > 4_000_000,
                  event.observedBitrate > 0 else { return nil }
            let now = item.currentTime()
            let ahead = item.loadedTimeRanges.map(\.timeRangeValue).first { $0.containsTime(now) }
                .map { CMTimeGetSeconds(CMTimeRangeGetEnd($0)) - CMTimeGetSeconds(now) } ?? 0
            self.init(speed: event.observedBitrate, ahead: ahead)
        }
    }

    /// When it last changed the stream: at most every 10 seconds, as each change restarts the picture.
    private var changed = Date.distantPast
    /// How often it has stepped down. Each time, a better stream waits twice as long, up to five minutes, so a link that
    /// comes and goes doesn't keep restarting the picture.
    private var dips = 0
    /// Whether the last reading said a better stream would fit: a step up waits for two in a row, as the link has bursts.
    private var wasBetter = false

    /// What to ask for instead, in bits a second (0 for the original), or nil to leave the stream as it is: one that
    /// carries `bitrate` of the original's `full`, asked for with `cap`.
    mutating func step(_ link: Link, bitrate: Int, full: Int, cap: Int, at now: Date = .now) -> Int? {
        let fits = Double(full) * 1.2 < link.speed
        let target = fits ? 0 : Self.cap(link.speed)
        // A dip the stream has enough fetched to ride out isn't worth restarting the picture for.
        let tooSlow = Double(bitrate) > link.speed && link.ahead < 30
        let better = bitrate < full && (fits || target > bitrate * 3 / 2)
        let since = now.timeIntervalSince(changed)
        let stepsUp = better && wasBetter && since > min(10 * pow(2, Double(dips)), 300)
        wasBetter = better
        guard since > 10, tooSlow || stepsUp, target != cap else { return nil }
        (changed, wasBetter) = (now, false)
        if tooSlow { dips += 1 }
        return target
    }

    /// Bits a second to ask for: under the link's speed, which varies, and no more than the server's own HEVC needs to
    /// look as the original does (12 Mbps, picked from side-by-side pictures, Dec 11). 0 asks for the original.
    static func cap(_ speed: Double) -> Int {
        speed > 0 ? Int(min(max(speed * 0.7, 1_000_000), 12_000_000)) : 0
    }
}
