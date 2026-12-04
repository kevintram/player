import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct AVFoundationMediaInspector: MediaInspectorProtocol {
    static let maxArtworkPixelSize = 600
    private static let jpegCompressionQuality: CGFloat = 0.85

    func inspect(url: URL) async throws -> MediaMetadata {
        try Task.checkCancellation()
        let asset = AVURLAsset(url: url)

        let isPlayable: Bool
        let cmDuration: CMTime
        let commonMetadata: [AVMetadataItem]
        do {
            (isPlayable, cmDuration, commonMetadata) = try await asset.load(.isPlayable, .duration, .commonMetadata)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            if case .loaded(true) = asset.status(of: .isPlayable) {
                isPlayable = true
                cmDuration = try await loadOptional { try await asset.load(.duration) } ?? .zero
                commonMetadata = try await loadOptional { try await asset.load(.commonMetadata) } ?? []
            } else {
                throw MediaInspectionError.unplayable(url.lastPathComponent)
            }
        }

        guard isPlayable else {
            throw MediaInspectionError.unplayable(url.lastPathComponent)
        }

        let seconds = CMTimeGetSeconds(cmDuration)
        let duration = (seconds.isFinite && seconds > 0) ? seconds : 0
        let format = SupportedMediaFormat(url: url)

        let hasVideo: Bool
        let title: String?
        let embeddedArtwork: Data?

        // Audio container extensions (mp3/m4a/m4b/etc.) sometimes embed album art as a single-frame video track;
        // skip track probing (and avoid spawning a child task) for known audio-only formats.
        if let format, !format.isVideo {
            hasVideo = false
            title = try await loadTitle(from: commonMetadata)
            embeddedArtwork = try await loadEmbeddedArtwork(from: commonMetadata)
        } else {
            async let hasVideoTask = detectVideoTrack(in: asset)
            title = try await loadTitle(from: commonMetadata)
            embeddedArtwork = try await loadEmbeddedArtwork(from: commonMetadata)
            hasVideo = try await hasVideoTask
        }

        try Task.checkCancellation()

        var artworkData = embeddedArtwork
        if artworkData == nil && hasVideo {
            artworkData = try await generateVideoThumbnail(from: asset, duration: duration)
        }

        try Task.checkCancellation()

        return MediaMetadata(
            title: title,
            duration: duration,
            isVideo: hasVideo,
            artworkData: artworkData
        )
    }

    private func loadOptional<T>(_ body: () async throws -> T) async throws -> T? {
        do {
            return try await body()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            return nil
        }
    }

    private func loadTitle(from commonMetadata: [AVMetadataItem]) async throws -> String? {
        guard let titleItem = AVMetadataItem.metadataItems(
            from: commonMetadata,
            filteredByIdentifier: .commonIdentifierTitle
        ).first,
              let loaded = try await loadOptional({ try await titleItem.load(.stringValue) }) ?? nil else {
            return nil
        }
        let trimmed = loaded.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func loadEmbeddedArtwork(from commonMetadata: [AVMetadataItem]) async throws -> Data? {
        let artworkItems = AVMetadataItem.metadataItems(
            from: commonMetadata,
            filteredByIdentifier: .commonIdentifierArtwork
        )
        for artworkItem in artworkItems {
            try Task.checkCancellation()
            guard let rawData = try await loadOptional({ try await artworkItem.load(.dataValue) }) ?? nil,
                  !rawData.isEmpty else {
                continue
            }
            try Task.checkCancellation()
            if let jpeg = Self.jpegThumbnail(fromData: rawData, maxPixelSize: Self.maxArtworkPixelSize) {
                return jpeg
            }
        }
        return nil
    }

    private func detectVideoTrack(in asset: AVURLAsset) async throws -> Bool {
        try Task.checkCancellation()
        guard let videoTracks = try await loadOptional({ try await asset.loadTracks(withMediaType: .video) }),
              !videoTracks.isEmpty else {
            return false
        }
        for track in videoTracks {
            try Task.checkCancellation()
            if let (isPlayable, frameRate) = try await loadOptional({
                try await track.load(.isPlayable, .nominalFrameRate)
            }),
               isPlayable && frameRate > 0 {
                return true
            }
        }
        return false
    }

    private func generateVideoThumbnail(from asset: AVURLAsset, duration: Double) async throws -> Data? {
        try Task.checkCancellation()
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        let limit = CGFloat(Self.maxArtworkPixelSize)
        generator.maximumSize = CGSize(width: limit, height: limit)

        let targetSeconds = duration > 2 ? min(duration * 0.1, 10) : 0
        let targetTime = CMTime(seconds: targetSeconds, preferredTimescale: 600)

        guard let result = try await loadOptional({ try await generator.image(at: targetTime) }) else {
            return nil
        }
        try Task.checkCancellation()
        return Self.jpegThumbnail(from: result.image, maxPixelSize: Self.maxArtworkPixelSize)
    }

    /// Downsamples raw image bytes directly with ImageIO so multi-megapixel embedded artwork never decodes full-size bitmaps.
    static func jpegThumbnail(fromData rawData: Data, maxPixelSize: Int = maxArtworkPixelSize) -> Data? {
        guard !rawData.isEmpty, maxPixelSize > 0 else { return nil }
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        guard let source = CGImageSourceCreateWithData(rawData as CFData, sourceOptions as CFDictionary),
              CGImageSourceGetCount(source) > 0 else {
            return nil
        }
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: false
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) else {
            return nil
        }
        return encodeJPEG(from: thumbnail)
    }

    /// Encodes a `CGImage` (such as an `AVAssetImageGenerator` frame) directly to JPEG via `CGImageDestination`,
    /// scaling only if its pixel dimensions exceed `maxPixelSize`.
    static func jpegThumbnail(from cgImage: CGImage, maxPixelSize: Int = maxArtworkPixelSize) -> Data? {
        guard cgImage.width > 0, cgImage.height > 0, maxPixelSize > 0 else { return nil }
        let longestEdge = max(cgImage.width, cgImage.height)
        if longestEdge <= maxPixelSize {
            return encodeJPEG(from: cgImage)
        }
        let targetWidth: Int
        let targetHeight: Int
        if cgImage.width >= cgImage.height {
            targetWidth = maxPixelSize
            let scaled = (Double(cgImage.height) * Double(maxPixelSize) / Double(cgImage.width)).rounded()
            targetHeight = min(maxPixelSize, max(1, Int(scaled)))
        } else {
            targetHeight = maxPixelSize
            let scaled = (Double(cgImage.width) * Double(maxPixelSize) / Double(cgImage.height)).rounded()
            targetWidth = min(maxPixelSize, max(1, Int(scaled)))
        }
        guard let scaled = renderOpaqueRGB(cgImage, width: targetWidth, height: targetHeight) else {
            return nil
        }
        return encodeJPEG(from: scaled)
    }

    private static func encodeJPEG(from cgImage: CGImage) -> Data? {
        guard cgImage.width > 0, cgImage.height > 0 else { return nil }
        let imageToEncode: CGImage
        if needsNormalizationForJPEG(cgImage) {
            guard let normalized = renderOpaqueRGB(cgImage, width: cgImage.width, height: cgImage.height) else {
                return nil
            }
            imageToEncode = normalized
        } else {
            imageToEncode = cgImage
        }

        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: jpegCompressionQuality
        ]
        CGImageDestinationAddImage(destination, imageToEncode, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return output as Data
    }

    private static func needsNormalizationForJPEG(_ cgImage: CGImage) -> Bool {
        if hasAlphaChannel(cgImage) || cgImage.bitsPerComponent > 8 {
            return true
        }
        guard let colorSpace = cgImage.colorSpace else { return true }
        if colorSpace.model != .rgb {
            return true
        }
        if CGColorSpaceUsesExtendedRange(colorSpace) || CGColorSpaceUsesITUR_2100TF(colorSpace) {
            return true
        }
        if let name = colorSpace.name {
            switch name {
            case CGColorSpace.linearSRGB,
                 CGColorSpace.linearDisplayP3,
                 CGColorSpace.extendedLinearSRGB,
                 CGColorSpace.extendedLinearDisplayP3,
                 CGColorSpace.extendedLinearITUR_2020:
                return true
            default:
                break
            }
        }
        return false
    }

    private static func hasAlphaChannel(_ cgImage: CGImage) -> Bool {
        switch cgImage.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            return false
        case .first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly:
            return true
        @unknown default:
            return true
        }
    }

    private static func renderOpaqueRGB(_ cgImage: CGImage, width: Int, height: Int) -> CGImage? {
        let targetName: CFString = (cgImage.colorSpace?.isWideGamutRGB == true)
            ? CGColorSpace.displayP3
            : CGColorSpace.sRGB
        let colorSpace = CGColorSpace(name: targetName) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }
        context.interpolationQuality = .high
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        context.fill(rect)
        if cgImage.alphaInfo == .alphaOnly {
            context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        }
        context.draw(cgImage, in: rect)
        return context.makeImage()
    }
}
