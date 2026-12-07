package import CoreGraphics
import Domain
package import Foundation
import ImageIO

/// Immutable, `Sendable` decoded avatar ready for zero-decode `@MainActor` rendering.
package struct DecodedAvatar: Equatable, @unchecked Sendable {
    package let cgImage: CGImage
    package let pixelWidth: Int
    package let pixelHeight: Int
    package let contentHash: Int

    package init(cgImage: CGImage, contentHash: Int) {
        self.cgImage = cgImage
        self.pixelWidth = cgImage.width
        self.pixelHeight = cgImage.height
        self.contentHash = contentHash
    }

    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.contentHash == rhs.contentHash
            && lhs.pixelWidth == rhs.pixelWidth
            && lhs.pixelHeight == rhs.pixelHeight
    }
}

/// Strictly off-main ImageIO decoder & downsampler so raw image data is never decoded on `@MainActor`.
package enum AvatarImageDecoder {
    package static func decodeDownsampled(from data: Data, maxPixelSize: Int = 64) -> DecodedAvatar? {
        assertNotMainThread()
        guard !data.isEmpty, maxPixelSize > 0 else { return nil }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return DecodedAvatar(cgImage: thumbnail, contentHash: data.hashValue)
    }
}
