import AVFoundation
import Foundation
import UIKit

struct AVFoundationMediaInspector: MediaInspectorProtocol {
    func inspect(url: URL) async throws -> MediaMetadata {
        let asset = AVURLAsset(url: url)

        let isPlayable = try await asset.load(.isPlayable)
        guard isPlayable else {
            throw MediaInspectionError.unplayable(url.lastPathComponent)
        }

        let cmDuration = try await asset.load(.duration)
        let seconds = CMTimeGetSeconds(cmDuration)
        let duration = (seconds.isFinite && seconds > 0) ? seconds : 0

        let format = SupportedMediaFormat(url: url)
        let hasVideo = await detectVideoTrack(in: asset, format: format)

        let commonMetadata = try await asset.load(.commonMetadata)

        var title: String?
        if let titleItem = AVMetadataItem.metadataItems(
            from: commonMetadata,
            filteredByIdentifier: .commonIdentifierTitle
        ).first,
           let loaded = try? await titleItem.load(.stringValue) {
            let trimmed = loaded.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                title = trimmed
            }
        }

        var artworkData: Data?
        if let artworkItem = AVMetadataItem.metadataItems(
            from: commonMetadata,
            filteredByIdentifier: .commonIdentifierArtwork
        ).first,
           let rawData = try? await artworkItem.load(.dataValue),
           let image = UIImage(data: rawData) {
            artworkData = jpegThumbnail(from: image)
        }

        if artworkData == nil && hasVideo {
            artworkData = await generateVideoThumbnail(from: asset, duration: duration)
        }

        return MediaMetadata(
            title: title,
            duration: duration,
            isVideo: hasVideo,
            artworkData: artworkData
        )
    }

    private func detectVideoTrack(in asset: AVURLAsset, format: SupportedMediaFormat?) async -> Bool {
        // Audio container extensions (mp3/m4a/m4b/etc.) sometimes embed album art as a single-frame video track.
        if let format, !format.isVideo {
            return false
        }
        guard let videoTracks = try? await asset.loadTracks(withMediaType: .video), !videoTracks.isEmpty else {
            return false
        }
        for track in videoTracks {
            let isPlayable = (try? await track.load(.isPlayable)) ?? false
            let frameRate = (try? await track.load(.nominalFrameRate)) ?? 0
            if isPlayable && frameRate > 0 {
                return true
            }
        }
        return false
    }

    private func generateVideoThumbnail(from asset: AVURLAsset, duration: Double) async -> Data? {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 600, height: 600)

        let targetSeconds = duration > 2 ? min(duration * 0.1, 10) : 0
        let targetTime = CMTime(seconds: targetSeconds, preferredTimescale: 600)

        guard let result = try? await generator.image(at: targetTime) else {
            return nil
        }
        return jpegThumbnail(from: UIImage(cgImage: result.image))
    }

    private func jpegThumbnail(from image: UIImage) -> Data? {
        let maxDimension: CGFloat = 600
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }

        let scale = min(1, maxDimension / max(size.width, size.height))
        if scale >= 1 {
            return image.jpegData(compressionQuality: 0.85)
        }

        let targetSize = CGSize(
            width: floor(size.width * scale),
            height: floor(size.height * scale)
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        let resized = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
        return resized.jpegData(compressionQuality: 0.85)
    }
}
