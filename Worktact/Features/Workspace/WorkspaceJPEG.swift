import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum WorkspaceJPEG {
    typealias Failure = WorkspaceJPEGEnvelope.Failure
    static let maxInputBytes = 32 * 1_024 * 1_024
    private static let maxDimension = 16_384
    private static let maxPixels = 64_000_000

    struct Result: Sendable {
        let data: Data
        let thumbnail: CGImage

        fileprivate init(data: Data, thumbnail: CGImage) {
            self.data = data
            self.thumbnail = thumbnail
        }
    }

    /// Database/restore entry point. Do not call on the UI actor for a large import.
    nonisolated static func validate(_ data: Data) throws {
        _ = try decoded(data)
    }

    /// Only one currently selected representation is passed to this function.
    @concurrent static func prepare(_ data: Data) async throws -> CGImage {
        try Task.checkCancellation()
        guard data.count <= maxInputBytes else { throw Failure.oversized }
        let source = try opened(data, accepting: [.jpeg, .heic, .heif, .png])
        let properties: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: WorkspaceJPEGEnvelope.side
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, properties as CFDictionary),
              max(image.width, image.height) <= WorkspaceJPEGEnvelope.side,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
        else { throw Failure.invalid }
        try Task.checkCancellation()
        return try pixels(image, limit: WorkspaceJPEGEnvelope.side)
    }

    /// UIKit returns camera pixels, not an encoded library file. Normalize the
    /// orientation without using metadata dictionaries or the original file URL.
    @concurrent static func prepareCamera(_ image: CGImage, orientation: CGImagePropertyOrientation) async throws -> CGImage {
        try Task.checkCancellation()
        try bounds(image.width, image.height)
        let turns: Int
        let mirrored: Bool
        switch orientation {
        case .up: (turns, mirrored) = (0, false)
        case .right: (turns, mirrored) = (1, false)
        case .down: (turns, mirrored) = (2, false)
        case .left: (turns, mirrored) = (3, false)
        case .upMirrored: (turns, mirrored) = (0, true)
        case .leftMirrored: (turns, mirrored) = (1, true)
        case .downMirrored: (turns, mirrored) = (2, true)
        case .rightMirrored: (turns, mirrored) = (3, true)
        @unknown default: throw Failure.invalid
        }
        return try pixels(image, limit: WorkspaceJPEGEnvelope.side, turns: turns, mirrored: mirrored)
    }

    /// Manual rotation is applied once, to the normalized preview, before encoding.
    @concurrent static func encode(_ image: CGImage, turns: Int) async throws -> Result {
        try Task.checkCancellation()
        guard (0...3).contains(turns) else { throw Failure.invalid }
        try bounds(image.width, image.height)
        let clean = try pixels(image, limit: WorkspaceJPEGEnvelope.side, turns: turns)
        for quality in [0.88, 0.76, 0.64, 0.50] {
            try Task.checkCancellation()
            let raw = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(
                raw as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil
            ) else { throw Failure.invalid }
            let options: [CFString: Any] = [
                kCGImageDestinationLossyCompressionQuality: quality,
                kCGImagePropertyJFIFDictionary: [kCGImagePropertyJFIFIsProgressive: false]
            ]
            CGImageDestinationAddImage(destination, clean, options as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { throw Failure.invalid }
            guard raw.length <= WorkspaceJPEGEnvelope.limit else { continue }
            let data = try WorkspaceJPEGEnvelope.removingEncoderTags(raw as Data)
            return try Result(data: data, thumbnail: thumbnail(data))
        }
        throw Failure.oversized
    }

    static func thumbnail(_ data: Data) throws -> CGImage {
        try pixels(decoded(data), limit: 320)
    }

    private static func decoded(_ data: Data) throws -> CGImage {
        try WorkspaceJPEGEnvelope.check(data)
        let source = try opened(data, accepting: [.jpeg])
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, options),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
              max(image.width, image.height) <= WorkspaceJPEGEnvelope.side
        else { throw Failure.invalid }
        return image
    }

    private static func opened(_ data: Data, accepting types: [UTType]) throws -> CGImageSource {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, options),
              let type = CGImageSourceGetType(source),
              types.contains(where: { $0.identifier == (type as String) }),
              CGImageSourceGetStatus(source) == .statusComplete,
              CGImageSourceGetCount(source) == 1,
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int
        else { throw Failure.invalid }
        try bounds(width, height)
        return source
    }

    private static func bounds(_ width: Int, _ height: Int) throws {
        guard (1...maxDimension).contains(width), (1...maxDimension).contains(height),
              width * height <= maxPixels else { throw Failure.oversized }
    }

    /// Draw into new opaque sRGB pixels. No source color profile, auxiliary images,
    /// alpha channel, EXIF, location, timestamps or camera details are copied.
    private static func pixels(
        _ image: CGImage, limit: Int, turns: Int = 0, mirrored: Bool = false
    ) throws -> CGImage {
        let ratio = min(1, CGFloat(limit) / CGFloat(max(image.width, image.height)))
        let w = max(1, Int((CGFloat(image.width) * ratio).rounded()))
        let h = max(1, Int((CGFloat(image.height) * ratio).rounded()))
        let width = turns.isMultiple(of: 2) ? w : h
        let height = turns.isMultiple(of: 2) ? h : w
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ) else { throw Failure.invalid }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.translateBy(x: CGFloat(width) / 2, y: CGFloat(height) / 2)
        if mirrored { context.scaleBy(x: -1, y: 1) }
        context.rotate(by: -CGFloat(turns) * .pi / 2)
        context.draw(image, in: CGRect(
            x: -CGFloat(w) / 2, y: -CGFloat(h) / 2, width: CGFloat(w), height: CGFloat(h)
        ))
        guard let result = context.makeImage() else { throw Failure.invalid }
        return result
    }
}
