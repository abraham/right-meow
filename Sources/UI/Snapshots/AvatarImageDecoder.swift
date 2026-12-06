public import Foundation
public import CoreGraphics
import ImageIO
import Domain

/// Immutable, `Sendable` decoded avatar ready for zero-decode `@MainActor` rendering.
public struct DecodedAvatar: Equatable, @unchecked Sendable {
    public let cgImage: CGImage
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let contentHash: Int

    public init(cgImage: CGImage, contentHash: Int) {
        self.cgImage = cgImage
        self.pixelWidth = cgImage.width
        self.pixelHeight = cgImage.height
        self.contentHash = contentHash
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.contentHash == rhs.contentHash
            && lhs.pixelWidth == rhs.pixelWidth
            && lhs.pixelHeight == rhs.pixelHeight
    }
}

/// Strictly off-main ImageIO decoder & downsampler so raw image data is never decoded on `@MainActor`.
public enum AvatarImageDecoder {
    public static func decodeDownsampled(from data: Data, maxPixelSize: Int = 64) -> DecodedAvatar? {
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
