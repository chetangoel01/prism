import AVFoundation

/// Runs the iPhone app's Packer on a Mac: packs a downloaded file's subtitle files into a copy of it, then says what the
/// copy holds (each track's codec, language and sample description boxes, and the options in Apple's Subtitles menu),
/// beside what the original held. The app's own build settings, so it also checks Packer.swift compiles as the app does:
///   xcrun swiftc -swift-version 6 -default-isolation MainActor -enable-upcoming-feature NonisolatedNonsendingByDefault \
///       -parse-as-library ios/MediaManager/Packer.swift tests/pack-subtitles.swift -o /tmp/pack-subtitles
///   /tmp/pack-subtitles <video.mp4> <packed.mp4> '<language>|<Jellyfin's name for it>|<file.vtt>' ...
/// PACK_TYPES=m4v,mov (or mp4) tries only those file types, in that order; PACK_GROUPED=0 leaves the subtitle tracks
/// out of a group of alternatives. Both only to find out which way works.
@main struct PackSubtitles {
    static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard arguments.count >= 3 else {
            print("usage: pack-subtitles <video.mp4> <packed.mp4> '<language>|<name>|<file.vtt>' ...")
            exit(2)
        }
        let source = URL(fileURLWithPath: arguments[0]), destination = URL(fileURLWithPath: arguments[1])
        var tracks: [Packer.Track] = []
        for argument in arguments.dropFirst(2) {
            let parts = argument.split(separator: "|", maxSplits: 2).map(String.init)
            guard parts.count == 3, let text = try? String(contentsOfFile: parts[2], encoding: .utf8) else {
                print("can't read \(argument)")
                exit(2)
            }
            tracks.append(Packer.Track(language: parts[0], title: parts[1], cues: Cue.all(text)))
            print("\(parts[1]): \(tracks.last!.cues.count) lines")
        }
        for name in Packer.names(tracks) {
            print("named \(name.code) \(name.tag) \(name.title ?? "(plain)")\(name.forced ? " forced" : "")")
        }
        let environment = ProcessInfo.processInfo.environment
        let all: [String: AVFileType] = ["mp4": .mp4, "m4v": .m4v, "mov": .mov]
        let types = environment["PACK_TYPES"].map { $0.split(separator: ",").compactMap { all[String($0)] } } ?? [.mp4, .m4v, .mov]
        let grouped = environment["PACK_GROUPED"] != "0"
        print("types \(types.map(\.rawValue)), grouped \(grouped)")
        let started = Date()
        do {
            try await Packer.pack(source, with: tracks, into: destination, types: types, grouped: grouped)
        } catch {
            print("FAILED after \(Int(Date().timeIntervalSince(started))) s: \(error)")
            await describe(source)
            exit(1)
        }
        print("packed in \(String(format: "%.1f", Date().timeIntervalSince(started))) s")
        await describe(source)
        await describe(destination)
    }

    static func describe(_ file: URL) async {
        let asset = AVURLAsset(url: file)
        let bytes = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        let length = (try? await asset.load(.duration))?.seconds ?? -1
        print("\n\(file.path): \(bytes) bytes, \(String(format: "%.3f", length)) s")
        for track in (try? await asset.load(.tracks)) ?? [] {
            guard let loaded = try? await track.load(.formatDescriptions, .languageCode, .extendedLanguageTag, .isEnabled) else { continue }
            let (formats, language, tag, enabled) = loaded
            let format = formats.first
            let atoms = format.flatMap {
                CMFormatDescriptionGetExtension($0, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any]
            }
            print("  track \(track.trackID) \(track.mediaType.rawValue) \(format.map { fourCC(CMFormatDescriptionGetMediaSubType($0)) } ?? "?")"
                  + " language=\(language ?? "-") tag=\(tag ?? "-") enabled=\(enabled) boxes=\(atoms?.keys.sorted() ?? [])")
            if track.mediaType == .subtitle { await firstLines(of: track, in: asset) }
        }
        guard let group = try? await asset.loadMediaSelectionGroup(for: .legible) else { return print("  no Subtitles menu") }
        for option in group.options {
            let kinds: [(AVMediaCharacteristic, String)] = [(.machineGenerated, "machine-generated"), (.containsOnlyForcedSubtitles, "forced"),
                                                            (.transcribesSpokenDialogForAccessibility, "SDH")]
            let marked = kinds.filter { option.hasMediaCharacteristic($0.0) }.map(\.1)
            print("  menu: \"\(option.displayName)\" tag=\(option.extendedLanguageTag ?? "-") \(marked)")
        }
    }

    /// The first three lines with words, and when they show, as the player reads them.
    static func firstLines(of track: AVAssetTrack, in asset: AVAsset) async {
        guard let reader = try? AVAssetReader(asset: asset) else { return }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        reader.startReading()
        var count = 0, shown = 0
        while let sample = output.copyNextSampleBuffer() {
            count += 1
            guard shown < 3, let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            var bytes = [UInt8](repeating: 0, count: CMBlockBufferGetDataLength(block))
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes.count, destination: &bytes)
            guard bytes.count > 2 else { continue }
            let at = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            print("    \(String(format: "%.2f", at)) s: \(String(decoding: bytes.dropFirst(2), as: UTF8.self).replacing("\n", with: " / "))")
            shown += 1
        }
        print("    \(count) samples")
    }

    static func fourCC(_ code: FourCharCode) -> String {
        String(decoding: [24, 16, 8, 0].map { UInt8((code >> $0) & 0xFF) }, as: UTF8.self)
    }
}

/// Packer names its queue after the app's own id, which Sources/Models.swift holds.
nonisolated enum AppID { static let name = "pack-subtitles" }
