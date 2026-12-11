import Foundation
import ImageIO

/// Prepares artwork inputs for an iPod Photo. libgpod keeps the resulting paths
/// until the database is saved, so these copies live as long as the open device.
nonisolated final class PhotoArtwork {
    static let maxEdge = 140

    private struct CachedImage {
        let modified: Date
        let bytes: Int
        let fileNumber: UInt64
        let url: URL
    }

    private var directory: URL?
    private var cache: [URL: CachedImage] = [:]

    static func applies(modelCode: String?, appleUSBProductID: Int?) -> Bool {
        if appleUSBProductID == 0x1204 { return true }
        switch modelCode {
        case "A079", "A127", "9829", "9585", "9830", "9586": return true
        default: return false
        }
    }

    func prepare(_ url: URL) throws -> URL {
        let manager = FileManager.default
        let attributes = try manager.attributesOfItem(atPath: url.path)
        let modified = attributes[.modificationDate] as? Date
        let bytes = attributes[.size] as? Int
        let fileNumber = attributes[.systemFileNumber] as? UInt64
        if let cached = cache[url], cached.modified == modified, cached.bytes == bytes,
           cached.fileNumber == fileNumber {
            return cached.url
        }

        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        guard max(width, height) > Self.maxEdge else { return url }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Self.maxEdge
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              max(image.width, image.height) <= Self.maxEdge,
              let data = CoverArt.jpegData(image) else {
            throw CoverArt.WriteError.encodingFailed
        }

        if directory == nil {
            directory = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                        appropriateFor: manager.temporaryDirectory, create: true)
        }
        guard let directory else { throw CocoaError(.fileWriteUnknown) }
        let destination = directory.appendingPathComponent(UUID().uuidString + ".jpg")
        try data.write(to: destination, options: .atomic)
        if let modified, let bytes, let fileNumber {
            cache[url] = CachedImage(modified: modified, bytes: bytes, fileNumber: fileNumber, url: destination)
        }
        return destination
    }

    deinit {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }
}
