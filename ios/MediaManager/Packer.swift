import AVFoundation
import CoreMedia

/// Packs a download's text subtitles into its file, as subtitle tracks of their own, the way the TV app's downloads
/// carry theirs. Apple's player then lists them in its Subtitles menu by language ("English", "French (Canada)"), as
/// it lists a stream's, instead of offering only the subtitles iOS makes from the sound ("Transcribed"); and they
/// follow the picture into picture in picture and AirPlay. The picture and the sound are copied as they are, Dolby
/// Vision, HDR and Atmos kept, into a new file beside the old, which then takes its place. Plain Foundation and
/// AVFoundation, so tests/pack-subtitles.swift runs it on a Mac.
nonisolated enum Packer {
    /// One downloaded subtitle file's lines, in the language Jellyfin gives ("eng", or ""), with Jellyfin's name for it
    /// ("Canadian - French - SUBRIP"), which tells a region or a script the language code doesn't.
    struct Track: Sendable {
        let language: String
        let title: String
        let cues: [Cue]
    }

    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    /// Writes `source`'s picture and sound with these subtitles to `destination`, replacing any subtitles it had. MP4
    /// first, as the file is named; then Apple's variant of it, then QuickTime's, wherever one refuses or fails.
    /// `types` and `grouped` are for tests/pack-subtitles.swift, to try one way at a time.
    @concurrent static func pack(_ source: URL, with tracks: [Track], into destination: URL,
                                 types: [AVFileType] = [.mp4, .m4v, .mov], grouped: Bool = true) async throws {
        let tracks = englishFirst(tracks)
        let asset = AVURLAsset(url: source)
        let length = try await asset.load(.duration)
        let media = try await asset.load(.tracks).filter { $0.mediaType == .video || $0.mediaType == .audio }
        guard !media.isEmpty, length.seconds > 0 else { throw Failure(description: "The file has no picture or sound.") }

        // Each picture and sound track as it is, with what it says of itself.
        var copies: [(track: AVAssetTrack, format: CMFormatDescription?, transform: CGAffineTransform, scale: CMTimeScale,
                      language: String?, tag: String?)] = []
        for track in media {
            let (formats, transform, scale, language, tag) = try await track.load(.formatDescriptions, .preferredTransform,
                                                                                  .naturalTimeScale, .languageCode, .extendedLanguageTag)
            copies.append((track, formats.first, transform, scale, language, tag))
        }
        let named = names(tracks)
        let formats = try named.map { try textFormat(forced: $0.forced) }
        let sampled = try zip(tracks, formats).map { try samples($0.cues, until: length, format: $1) }

        var failure: any Error = Failure(description: "No file type takes this picture, sound and subtitles together.")
        for type in types {
            let suffix = type == .mov ? "mov" : type == .m4v ? "m4v" : "mp4"
            let target = destination.deletingPathExtension().appendingPathExtension(suffix)
            try? FileManager.default.removeItem(at: target)
            let writer = try AVAssetWriter(outputURL: target, fileType: type)
            writer.shouldOptimizeForNetworkUse = false
            var inputs: [AVAssetWriterInput] = []
            for copy in copies {
                let input = AVAssetWriterInput(mediaType: copy.track.mediaType, outputSettings: nil, sourceFormatHint: copy.format)
                input.expectsMediaDataInRealTime = false
                // Only a picture's: setting a sound's time scale throws an exception, which nothing here can catch.
                if copy.track.mediaType == .video {
                    input.transform = copy.transform
                    if copy.scale > 0 { input.mediaTimeScale = copy.scale }
                }
                if let language = copy.language { input.languageCode = language }
                if let tag = copy.tag { input.extendedLanguageTag = tag }
                inputs.append(input)
            }
            var subtitleInputs: [AVAssetWriterInput] = []
            for (name, format) in zip(named, formats) {
                let input = AVAssetWriterInput(mediaType: .subtitle, outputSettings: nil, sourceFormatHint: format)
                input.expectsMediaDataInRealTime = false
                input.languageCode = name.code
                input.extendedLanguageTag = name.tag
                if let title = name.title {
                    let item = AVMutableMetadataItem()
                    item.identifier = .commonIdentifierTitle
                    item.value = title as NSString
                    item.extendedLanguageTag = name.tag
                    input.metadata = [item]
                }
                subtitleInputs.append(input)
            }
            guard (inputs + subtitleInputs).allSatisfy({ writer.canAdd($0) }) else { continue }
            for input in inputs + subtitleInputs { writer.add(input) }
            // One group of alternatives, none on by default: Apple's player offers them in its Subtitles menu.
            if grouped, !subtitleInputs.isEmpty {
                let group = AVAssetWriterInputGroup(inputs: subtitleInputs, defaultInput: nil)
                guard writer.canAdd(group) else { continue }
                writer.add(group)
            }
            do {
                try await write(asset, copies.map { $0.track }, into: writer, inputs, subtitles: Array(zip(subtitleInputs, sampled)))
                if target != destination {
                    try? FileManager.default.removeItem(at: destination)
                    try FileManager.default.moveItem(at: target, to: destination)
                }
                try await check(destination, against: asset, length: length, subtitles: named)
                return
            } catch {
                try? FileManager.default.removeItem(at: target)
                try? FileManager.default.removeItem(at: destination)
                failure = error
            }
        }
        throw failure
    }

    // MARK: Writing

    /// Copies each track's samples and appends each subtitle track's, all at once, as the writer interleaves them.
    private static func write(_ asset: AVAsset, _ tracks: [AVAssetTrack], into writer: AVAssetWriter, _ inputs: [AVAssetWriterInput],
                              subtitles: [(AVAssetWriterInput, [CMSampleBuffer])]) async throws {
        let reader = try AVAssetReader(asset: asset)
        var feeds: [Feed] = []
        for (track, input) in zip(tracks, inputs) {
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { throw Failure(description: "A track of the file can’t be read as it is.") }
            reader.add(output)
            feeds.append(Feed(input) { output.copyNextSampleBuffer() })
        }
        for (input, samples) in subtitles {
            var next = samples.makeIterator()
            feeds.append(Feed(input) { next.next() })
        }
        guard reader.startReading() else { throw reader.error ?? Failure(description: "The file can’t be read.") }
        guard writer.startWriting() else {
            reader.cancelReading()
            throw writer.error ?? Failure(description: "The new file can’t be written.")
        }
        writer.startSession(atSourceTime: .zero)
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let group = DispatchGroup()
            for feed in feeds { feed.start(in: group) }
            group.notify(queue: .global()) { done.resume() }
        }
        if reader.status == .failed || writer.status == .failed || feeds.contains(where: \.failed) {
            reader.cancelReading()
            writer.cancelWriting()
            throw writer.error ?? reader.error ?? Failure(description: "The copy stopped part way.")
        }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? Failure(description: "The new file didn’t finish.") }
    }

    /// One track's samples going into the writer, from its own queue, whenever the writer is ready for more.
    private final class Feed: @unchecked Sendable {
        private let input: AVAssetWriterInput
        private let next: () -> CMSampleBuffer?
        private let queue = DispatchQueue(label: AppID.name + ".packer")
        private var isDone = false
        private(set) var failed = false

        init(_ input: AVAssetWriterInput, next: @escaping () -> CMSampleBuffer?) {
            self.input = input
            self.next = next
        }

        func start(in group: DispatchGroup) {
            group.enter()
            input.requestMediaDataWhenReady(on: queue) { [self] in
                guard !isDone else { return }
                while input.isReadyForMoreMediaData {
                    guard let sample = next() else { return finish(group) }
                    if !input.append(sample) {
                        failed = true
                        return finish(group)
                    }
                }
            }
        }

        private func finish(_ group: DispatchGroup) {
            isDone = true
            input.markAsFinished()
            group.leave()
        }
    }

    /// The new file plays as long as the old, has the same picture and sound, each described as before (Dolby Vision's
    /// box and all), and lists every subtitle track in Apple's menu, or it isn't kept.
    private static func check(_ file: URL, against source: AVAsset, length: CMTime,
                              subtitles: [(code: String, tag: String, title: String?, forced: Bool)]) async throws {
        let asset = AVURLAsset(url: file)
        let made = try await asset.load(.duration)
        guard abs(made.seconds - length.seconds) <= 2 else { throw Failure(description: "The new file is a different length.") }
        func described(_ asset: AVAsset) async throws -> [String] {
            var found: [String] = []
            for track in try await asset.load(.tracks) where track.mediaType == .video || track.mediaType == .audio {
                guard let format = try await track.load(.formatDescriptions).first else { continue }
                let atoms = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms)
                let names = ((atoms as? [String: Any])?.keys.sorted() ?? []).joined(separator: ",")
                found.append("\(track.mediaType.rawValue) \(CMFormatDescriptionGetMediaSubType(format)) \(names)")
            }
            return found
        }
        let before = try await described(source), after = try await described(asset)
        guard before == after else { throw Failure(description: "The new file describes its picture or sound differently: \(after), not \(before).") }
        let wanted = subtitles.filter { !$0.forced }
        guard !wanted.isEmpty else { return }
        // Apple's menu lists each track by its tag, and adds a forced-only option for each by itself: those aren't counted.
        let group = try await asset.loadMediaSelectionGroup(for: .legible)
        let listed = (group?.options ?? []).filter {
            !$0.hasMediaCharacteristic(.machineGenerated) && !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles)
        }
        let missing = wanted.filter { want in !listed.contains { $0.extendedLanguageTag == want.tag } }
        guard missing.isEmpty, listed.count >= wanted.count else {
            throw Failure(description: "The new file’s Subtitles menu lists \(listed.map(\.displayName)), not every one of \(wanted.map(\.tag)).")
        }
    }

    // MARK: Subtitle samples

    /// A 3GPP timed text description, the kind of subtitle track Apple's player reads in MP4: centred at the bottom.
    /// The player draws the lines in the person's caption style, as it does a stream's. A forced track (only the lines
    /// in another language) is marked as all forced, so the player shows it by itself while
    /// subtitles are off, as Apple's do.
    private static func textFormat(forced: Bool) throws -> CMFormatDescription {
        func key(_ name: CFString) -> String { name as String }
        let flags = forced ? UInt32(truncatingIfNeeded: kCMTextDisplayFlag_allSubtitlesForced | kCMTextDisplayFlag_forcedSubtitlesPresent) : 0
        let white: [String: Any] = [key(kCMTextFormatDescriptionColor_Red): 255, key(kCMTextFormatDescriptionColor_Green): 255,
                                    key(kCMTextFormatDescriptionColor_Blue): 255, key(kCMTextFormatDescriptionColor_Alpha): 255]
        let clear: [String: Any] = [key(kCMTextFormatDescriptionColor_Red): 0, key(kCMTextFormatDescriptionColor_Green): 0,
                                    key(kCMTextFormatDescriptionColor_Blue): 0, key(kCMTextFormatDescriptionColor_Alpha): 0]
        let box: [String: Any] = [key(kCMTextFormatDescriptionRect_Top): 0, key(kCMTextFormatDescriptionRect_Left): 0,
                                  key(kCMTextFormatDescriptionRect_Bottom): 0, key(kCMTextFormatDescriptionRect_Right): 0]
        let style: [String: Any] = [key(kCMTextFormatDescriptionStyle_StartChar): 0, key(kCMTextFormatDescriptionStyle_EndChar): 0,
                                    key(kCMTextFormatDescriptionStyle_Font): 1, key(kCMTextFormatDescriptionStyle_FontFace): 0,
                                    key(kCMTextFormatDescriptionStyle_ForegroundColor): white,
                                    key(kCMTextFormatDescriptionStyle_FontSize): 18]
        let extensions: [String: Any] = [
            key(kCMTextFormatDescriptionExtension_DisplayFlags): NSNumber(value: Int32(bitPattern: flags)),
            key(kCMTextFormatDescriptionExtension_BackgroundColor): clear,
            key(kCMTextFormatDescriptionExtension_DefaultTextBox): box,
            key(kCMTextFormatDescriptionExtension_DefaultStyle): style,
            key(kCMTextFormatDescriptionExtension_HorizontalJustification): 1,     // Centred.
            key(kCMTextFormatDescriptionExtension_VerticalJustification): -1,      // At the bottom.
            key(kCMTextFormatDescriptionExtension_FontTable): ["1": "Sans-Serif"],
        ]
        var format: CMFormatDescription?
        let status = CMFormatDescriptionCreate(allocator: kCFAllocatorDefault, mediaType: kCMMediaType_Subtitle,
                                               mediaSubType: kCMTextFormatType_3GText, extensions: extensions as CFDictionary,
                                               formatDescriptionOut: &format)
        guard status == noErr, let format else { throw Failure(description: "Subtitles can’t be described (\(status)).") }
        return format
    }

    /// The track's samples from start to end, back to back: each the lines on screen then, or none between them.
    /// Lines on screen together are one sample, as the player draws them together.
    static func samples(_ cues: [Cue], until length: CMTime, format: CMFormatDescription) throws -> [CMSampleBuffer] {
        let end = length.seconds
        let times = Set(cues.flatMap { [$0.start, $0.end] } + [0, end]).filter { $0 >= 0 && $0 <= end }.sorted()
        var spans: [(start: Double, end: Double, text: String)] = []
        var cues = cues.sorted { $0.start < $1.start }[...]
        var on: [Cue] = []
        for (from, to) in zip(times, times.dropFirst()) where to > from {
            on.removeAll { $0.end <= from }
            while let first = cues.first, first.start <= from {
                if first.end > from { on.append(first) }
                cues = cues.dropFirst()
            }
            let text = on.map(\.text).joined(separator: "\n")
            if let last = spans.last, last.text == text {
                spans[spans.count - 1].end = to
            } else {
                spans.append((from, to, text))
            }
        }
        // In whole milliseconds, none of no length, and gaps cut into pieces of at most ten seconds, so no sample runs on
        // for minutes.
        var made: [CMSampleBuffer] = []
        var at = 0
        for span in spans {
            let end = Int((span.end * 1000).rounded())
            while at < end {
                let next = span.text.isEmpty ? min(end, at + 10_000) : end
                made.append(try sample(span.text, from: at, to: next, format: format))
                at = next
            }
        }
        return made
    }

    /// One 3GPP text sample: the text's length in two bytes, then the text in UTF-8.
    private static func sample(_ text: String, from start: Int, to end: Int, format: CMFormatDescription) throws -> CMSampleBuffer {
        var utf8 = Array(text.utf8)
        while utf8.count > 65_535 { utf8 = Array(String(decoding: utf8.dropLast(4), as: UTF8.self).utf8) }
        let bytes = [UInt8(utf8.count >> 8), UInt8(utf8.count & 0xFF)] + utf8
        var block: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: bytes.count,
                                                        blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
                                                        dataLength: bytes.count, flags: kCMBlockBufferAssureMemoryNowFlag,
                                                        blockBufferOut: &block)
        guard status == noErr, let block else { throw Failure(description: "A subtitle line can’t be written (\(status)).") }
        status = bytes.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0,
                                                                       dataLength: bytes.count) }
        guard status == noErr else { throw Failure(description: "A subtitle line can’t be written (\(status)).") }
        let from = CMTime(value: CMTimeValue(start), timescale: 1000), to = CMTime(value: CMTimeValue(end), timescale: 1000)
        var timing = CMSampleTimingInfo(duration: to - from, presentationTimeStamp: from, decodeTimeStamp: .invalid)
        var size = bytes.count
        var sample: CMSampleBuffer?
        status = CMSampleBufferCreate(allocator: kCFAllocatorDefault, dataBuffer: block, dataReady: true, makeDataReadyCallback: nil,
                                      refcon: nil, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 1,
                                      sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample)
        guard status == noErr, let sample else { throw Failure(description: "A subtitle line can’t be written (\(status)).") }
        return sample
    }

    // MARK: Languages

    /// English first in Apple's menu, plain before forced, then the rest as Jellyfin lists them.
    static func englishFirst(_ tracks: [Track]) -> [Track] {
        func rank(_ track: Track) -> Int {
            guard terminology(track.language) == "eng" || track.language.lowercased() == "en" else { return 2 }
            return track.title.lowercased().contains("forced") ? 1 : 0
        }
        return tracks.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }

    /// What each track is called in Apple's menu: its language (ISO 639-2/T, as MP4 has it) and its language tag, with
    /// a region or script where Jellyfin's name gives one, so two French tracks read "French" and "French (Canada)".
    /// A forced track is marked so, and the player names it. Of the rest, one whose tag another shares gets a name of
    /// its own, else the menu would list the same name twice: "(SDH)", or a number after the first.
    static func names(_ tracks: [Track]) -> [(code: String, tag: String, title: String?, forced: Bool)] {
        let tags = tracks.map { track -> (code: String, tag: String, forced: Bool, sdh: Bool) in
            let language = Locale.Language(identifier: terminology(track.language)).languageCode
            let code = terminology(language?.identifier(.alpha3) ?? track.language)
            let base = language?.identifier(.alpha2) ?? language?.identifier ?? code
            let words = track.title.lowercased()
            var tag = base.isEmpty ? "und" : base
            if words.contains("simplified") { tag += "-Hans" } else if words.contains("traditional") { tag += "-Hant" }
            if words.contains("canad") { tag += "-CA" }
            else if words.contains("latin") || words.contains("latam") { tag += "-419" }
            else if words.contains("brazil") || words.contains("brasil") { tag += "-BR" }
            else if words.contains("castilian") || words.contains("spain") { tag += "-ES" }
            else if words.contains("portugal") || words.contains("european portuguese") { tag += "-PT" }
            return (code.isEmpty ? "und" : code, tag, words.contains("forced"), words.contains("sdh") || words.contains("hearing"))
        }
        return zip(tracks, tags).enumerated().map { number, pair in
            let (track, info) = pair
            let alike = tags.filter { $0.tag == info.tag && !$0.forced }
            guard !info.forced, alike.count > 1 else { return (info.code, info.tag, nil, info.forced) }
            let name = Locale.current.localizedString(forIdentifier: info.tag) ?? track.title
            if info.sdh { return (info.code, info.tag, "\(name) (SDH)", false) }
            let plain = tags.prefix(number + 1).filter { $0.tag == info.tag && !$0.forced && !$0.sdh }.count
            return (info.code, info.tag, plain == 1 ? nil : "\(name) \(plain)", false)
        }
    }

    /// ISO 639-2/T for the bibliographic codes some files use ("fre" is "fra").
    private static func terminology(_ code: String) -> String {
        let bibliographic = ["alb": "sqi", "arm": "hye", "baq": "eus", "bur": "mya", "chi": "zho", "cze": "ces", "dut": "nld",
                             "fre": "fra", "geo": "kat", "ger": "deu", "gre": "ell", "ice": "isl", "mac": "mkd", "mao": "mri",
                             "may": "msa", "per": "fas", "rum": "ron", "slo": "slk", "tib": "bod", "wel": "cym"]
        let code = code.lowercased()
        return bibliographic[code] ?? code
    }
}

/// One line of subtitles and when it is on screen. A download's subtitles are files beside it until they are packed
/// into it, and the overlay draws them meanwhile. As the Mac's.
nonisolated struct Cue: Sendable {
    let start, end: Double
    let text: String

    /// The lines of a WebVTT file, the format Jellyfin gives every text subtitle in.
    static func all(_ vtt: String) -> [Cue] {
        vtt.replacing("\r\n", with: "\n").components(separatedBy: "\n\n").compactMap { block in
            let lines = block.split(separator: "\n")
            guard let index = lines.firstIndex(where: { $0.contains("-->") }) else { return nil }
            let times = lines[index].components(separatedBy: "-->")
            guard times.count == 2, let start = seconds(times[0]), let end = seconds(times[1]) else { return nil }
            let text = lines[(index + 1)...].joined(separator: "\n").replacing(/<[^>]*>/, with: "")
                .replacing("&lt;", with: "<").replacing("&gt;", with: ">").replacing("&nbsp;", with: " ").replacing("&amp;", with: "&")
            return text.isEmpty ? nil : Cue(start: start, end: end, text: text)
        }
    }

    /// "01:02:03.456" or "02:03.456", with any cue settings after it.
    private static func seconds(_ text: String) -> Double? {
        guard let word = text.split(separator: " ").first else { return nil }
        let parts = word.replacing(",", with: ".").split(separator: ":")
        let numbers = parts.compactMap { Double($0) }
        guard (2...3).contains(parts.count), numbers.count == parts.count else { return nil }
        return numbers.reduce(0) { $0 * 60 + $1 }
    }
}
