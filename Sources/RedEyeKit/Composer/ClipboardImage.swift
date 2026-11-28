import Foundation
import ImageIO
import UniformTypeIdentifiers

enum ClipboardImage {
    static func png(fromTIFF data: Data) throws -> Data {
        let filename = "Pasted Image.tiff"
        let limit = ComposerAttachmentLimits.default.maxImageBytes
        guard data.count <= limit else {
            throw ComposerAttachmentError.imageTooLarge(filename: filename, byteCount: data.count, limit: limit)
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 4096
              ] as CFDictionary) else { throw ComposerAttachmentError.unsupportedImageType(filename: filename) }
        let result = NSMutableData()
        guard let encoder = CGImageDestinationCreateWithData(result, UTType.png.identifier as CFString, 1, nil) else {
            throw ComposerAttachmentError.unsupportedImageType(filename: filename)
        }
        CGImageDestinationAddImage(encoder, image, nil)
        guard CGImageDestinationFinalize(encoder) else { throw ComposerAttachmentError.unsupportedImageType(filename: filename) }
        return result as Data
    }
}
