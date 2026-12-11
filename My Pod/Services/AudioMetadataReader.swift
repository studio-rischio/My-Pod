import AudioToolbox
import AVFoundation
import CoreMedia
import Foundation

/// Audio properties read from a file via AVAsset, used to populate the iPod's
/// track metadata (`tracklen`, `bitrate`, `samplerate`, `filetype`).
struct AudioFileProperties: Sendable, Equatable {
    var durationMS: Int      // ms
    var bitrate: Int         // kbps
    var sampleRate: Int      // Hz
    var filetypeString: String?
}

/// Stateless helper. AVAsset reads cheaply — just the format atoms — so this is
/// fast enough to run synchronously per-track during a sync.
enum AudioMetadataReader {
    /// Read only the album tag. The scanner samples at most two files per
    /// folder; opening every asset during a library scan would be expensive.
    ///
    /// FLAC needs the second lookup: AVFoundation leaves `commonMetadata` empty
    /// for it and surfaces Vorbis comments only through `metadata`, under the
    /// `org.xiph.vorbis-comment` format with identifiers such as `vorb/ALBUM`.
    /// There is no public constant for that key space, hence the literal.
    /// Measured on a 308-album FLAC library: the common key matched none of
    /// them, the Vorbis identifier matched the 297 that carry a tag.
    nonisolated static func albumName(_ url: URL) async -> String? {
        let asset = AVURLAsset(url: url)
        if let items = try? await asset.load(.commonMetadata),
           let item = items.first(where: { $0.commonKey == .commonKeyAlbumName }),
           let name = await trimmedString(of: item) {
            return name
        }
        let vorbisAlbum = AVMetadataIdentifier(rawValue: "vorb/ALBUM")
        guard let items = try? await asset.load(.metadata),
              let item = items.first(where: { $0.identifier == vorbisAlbum }),
              let name = await trimmedString(of: item) else { return nil }
        return name
    }

    nonisolated static func genre(_ url: URL) async -> String? {
        // Core Audio resolves both free-text tags and numeric iTunes/ID3 genres.
        if let genre = audioFileGenre(url) {
            return genre
        }

        let asset = AVURLAsset(url: url)
        guard let metadata = try? await asset.load(.metadata) else { return nil }
        for item in metadata {
            switch item.identifier?.rawValue {
            case "itsk/%A9gen", "id3/TCON", "mdta/com.apple.quicktime.genre":
                if let genre = await trimmedString(of: item) { return genre }
            case let identifier? where identifier.uppercased() == "VORB/GENRE":
                if let genre = await trimmedString(of: item) { return genre }
            default:
                continue
            }
        }
        return nil
    }

    private nonisolated static func audioFileGenre(_ url: URL) -> String? {
        var file: AudioFileID?
        guard AudioFileOpenURL(url as CFURL, .readPermission, 0, &file) == noErr,
              let file else { return nil }
        defer { AudioFileClose(file) }

        var info: Unmanaged<CFDictionary>?
        var size = UInt32(MemoryLayout.size(ofValue: info))
        guard AudioFileGetProperty(file, kAudioFilePropertyInfoDictionary, &size, &info) == noErr,
              let dictionary = info?.takeRetainedValue() as? [String: Any],
              let genre = dictionary[kAFInfoDictionary_Genre] as? String else { return nil }
        let trimmed = genre.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private nonisolated static func trimmedString(of item: AVMetadataItem) async -> String? {
        guard let value = try? await item.load(.stringValue) else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func read(_ url: URL) async -> AudioFileProperties {
        let asset = AVURLAsset(url: url)

        let duration = (try? await asset.load(.duration)) ?? .zero
        let durationMS = Int((duration.seconds.isFinite ? duration.seconds : 0) * 1000.0)

        guard let track = try? await asset.loadTracks(withMediaType: .audio).first else {
            return AudioFileProperties(
                durationMS: durationMS,
                bitrate: 0,
                sampleRate: 0,
                filetypeString: filetypeFromExtension(url)
            )
        }

        let dataRate = (try? await track.load(.estimatedDataRate)) ?? 0
        let bitrate = max(0, Int(dataRate / 1000))   // bits/s → kbps

        let descriptions = (try? await track.load(.formatDescriptions)) ?? []
        let asbd = descriptions
            .compactMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }
            .first
        let sampleRate = Int(asbd?.mSampleRate ?? 0)

        let filetype = filetypeFromCodec(asbd?.mFormatID) ?? filetypeFromExtension(url)

        return AudioFileProperties(
            durationMS: durationMS,
            bitrate: bitrate,
            sampleRate: sampleRate,
            filetypeString: filetype
        )
    }

    private static func filetypeFromCodec(_ codec: AudioFormatID?) -> String? {
        guard let codec else { return nil }
        switch codec {
        case kAudioFormatAppleLossless: return "Apple Lossless audio file"
        case kAudioFormatMPEG4AAC,
             kAudioFormatMPEG4AAC_HE,
             kAudioFormatMPEG4AAC_HE_V2,
             kAudioFormatMPEG4AAC_LD,
             kAudioFormatMPEG4AAC_ELD,
             kAudioFormatMPEG4AAC_ELD_SBR,
             kAudioFormatMPEG4AAC_ELD_V2,
             kAudioFormatMPEG4AAC_Spatial:
            return "AAC audio file"
        case kAudioFormatMPEGLayer3, kAudioFormatMPEGLayer2, kAudioFormatMPEGLayer1:
            return "MPEG audio file"
        case kAudioFormatLinearPCM:
            return "WAV audio file"
        default:
            return nil
        }
    }

    private static func filetypeFromExtension(_ url: URL) -> String? {
        switch url.pathExtension.lowercased() {
        case "mp3": "MPEG audio file"
        case "m4a", "m4b", "m4p", "aac": "AAC audio file"
        case "wav": "WAV audio file"
        case "aiff", "aif": "AIFF audio file"
        default: nil
        }
    }
}
