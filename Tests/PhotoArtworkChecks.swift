import CoreGraphics
import Foundation

@main
struct PhotoArtworkChecks {
    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }

        precondition(PhotoArtwork.applies(modelCode: "9830", appleUSBProductID: nil))
        precondition(PhotoArtwork.applies(modelCode: nil, appleUSBProductID: 0x1204))
        precondition(!PhotoArtwork.applies(modelCode: "9282", appleUSBProductID: 0x1203))
        precondition(!PhotoArtwork.applies(modelCode: "B029", appleUSBProductID: nil))
        precondition(!PhotoArtwork.applies(modelCode: nil, appleUSBProductID: nil))

        let input = root.appendingPathComponent("cover.jpg")
        let original = jpeg(width: 800, height: 600)
        try original.write(to: input)
        var artwork: PhotoArtwork? = PhotoArtwork()
        let prepared = try artwork!.prepare(input)
        let thumbnail = CoverArt.load(contentsOf: prepared)!
        precondition(prepared != input && thumbnail.width == 140 && thumbnail.height == 105)
        let repeated = try artwork!.prepare(input)
        precondition(repeated == prepared)
        let originalAfterPreparation = try Data(contentsOf: input)
        precondition(originalAfterPreparation == original)

        try jpeg(width: 260, height: 520).write(to: input, options: .atomic)
        let updated = try artwork!.prepare(input)
        let updatedThumbnail = CoverArt.load(contentsOf: updated)!
        precondition(updated != prepared && updatedThumbnail.width == 70 && updatedThumbnail.height == 140)
        precondition(FileManager.default.fileExists(atPath: prepared.path))

        try jpeg(width: 140, height: 100).write(to: input, options: .atomic)
        let small = try artwork!.prepare(input)
        precondition(small == input)

        artwork = nil
        precondition(!FileManager.default.fileExists(atPath: prepared.path))
        precondition(!FileManager.default.fileExists(atPath: updated.path))
        print("iPod Photo artwork checks passed with synthetic images.")
    }

    private static func jpeg(width: Int, height: Int) -> Data {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return CoverArt.jpegData(context.makeImage()!)!
    }
}
