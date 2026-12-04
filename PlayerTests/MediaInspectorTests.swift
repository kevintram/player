import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import Player

struct MediaInspectorTests {
    @Test
    func readsDurationAndAudioTypeFromRealWAVFile() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PlayerInspectorTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let wavURL = tempDir.appendingPathComponent("Test Tone.wav")
        try Self.writeSilentWAV(to: wavURL, durationSeconds: 2.0, sampleRate: 16_000)

        let inspector = AVFoundationMediaInspector()
        let metadata = try await inspector.inspect(url: wavURL)

        #expect(metadata.duration >= 1.9 && metadata.duration <= 2.1)
        #expect(metadata.isVideo == false)
    }

    @Test
    func rejectsCorruptNonMediaFile() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PlayerInspectorCorrupt-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let corruptURL = tempDir.appendingPathComponent("broken.mp3")
        try Data("not valid audio bytes".utf8).write(to: corruptURL)

        let inspector = AVFoundationMediaInspector()
        await #expect(throws: MediaInspectionError.unplayable("broken.mp3")) {
            _ = try await inspector.inspect(url: corruptURL)
        }
    }

    @Test
    func downsamplesOversizedArtworkHandlesEXIFColorSpacesAndCGImageRounding() throws {
        // 1. Oversized 2400x1200 JPEG is downsampled to exact 600x300 JPEG via ImageIO.
        let largeFormat = UIGraphicsImageRendererFormat()
        largeFormat.scale = 1
        largeFormat.opaque = true
        let largeJPEG = UIGraphicsImageRenderer(size: CGSize(width: 2400, height: 1200), format: largeFormat)
            .jpegData(withCompressionQuality: 0.9) { ctx in
                UIColor.systemIndigo.setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 2400, height: 1200))
            }

        let downsampled = try #require(AVFoundationMediaInspector.jpegThumbnail(fromData: largeJPEG))
        let downsampledInfo = try Self.inspectJPEG(downsampled)
        #expect(downsampledInfo.size == CGSize(width: 600, height: 300))

        // 2. EXIF Orientation 6 (90 deg CW) on 1200x2400 rotates upright to 600x300.
        let orientedSource = try #require(UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 2400), format: largeFormat).image { ctx in
            UIColor.systemBlue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 1200, height: 2400))
        }.cgImage)
        let orientedData = NSMutableData()
        let orientedDest = try #require(CGImageDestinationCreateWithData(orientedData, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(orientedDest, orientedSource, [kCGImagePropertyOrientation: 6] as CFDictionary)
        #expect(CGImageDestinationFinalize(orientedDest))
        let uprightThumb = try #require(AVFoundationMediaInspector.jpegThumbnail(fromData: orientedData as Data))
        #expect(try Self.inspectJPEG(uprightThumb).size == CGSize(width: 600, height: 300))

        // 3. Small 180x120 PNG with alpha is NOT upscaled and flattens cleanly to valid 8-bit sRGB JPEG.
        let smallFormat = UIGraphicsImageRendererFormat()
        smallFormat.scale = 1
        smallFormat.opaque = false
        let smallPNG = UIGraphicsImageRenderer(size: CGSize(width: 180, height: 120), format: smallFormat)
            .pngData { ctx in
                UIColor.systemTeal.withAlphaComponent(0.5).setFill()
                ctx.fill(CGRect(x: 20, y: 20, width: 140, height: 80))
            }
        let smallThumb = try #require(AVFoundationMediaInspector.jpegThumbnail(fromData: smallPNG))
        #expect(try Self.inspectJPEG(smallThumb).size == CGSize(width: 180, height: 120))

        // 4. Direct CGImage encoding: <= 600px stays exact, and IEEE-754 tricky width 1109 pins longest edge to exact 600px (not 599).
        let directCG = try #require(UIGraphicsImageRenderer(size: CGSize(width: 480, height: 270), format: largeFormat).image { ctx in
            UIColor.systemOrange.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 480, height: 270))
        }.cgImage)
        let directData = try #require(AVFoundationMediaInspector.jpegThumbnail(from: directCG))
        #expect(try Self.inspectJPEG(directData).size == CGSize(width: 480, height: 270))

        let trickyCG = try #require(UIGraphicsImageRenderer(size: CGSize(width: 1109, height: 800), format: largeFormat).image { ctx in
            UIColor.systemGreen.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 1109, height: 800))
        }.cgImage)
        let trickyData = try #require(AVFoundationMediaInspector.jpegThumbnail(from: trickyCG))
        #expect(try Self.inspectJPEG(trickyData).size.width == 600)

        // 5. Display P3 wide-gamut CGImage > 600px preserves Display P3 (not clipped to untagged DeviceRGB),
        //    and CMYK CGImage normalizes to 8-bit RGB JPEG.
        let p3Space = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let p3Ctx = try #require(CGContext(
            data: nil,
            width: 800,
            height: 800,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: p3Space,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ))
        p3Ctx.setFillColor(red: 0, green: 0.9, blue: 0.2, alpha: 1)
        p3Ctx.fill(CGRect(x: 0, y: 0, width: 800, height: 800))
        let p3Image = try #require(p3Ctx.makeImage())
        let p3Data = try #require(AVFoundationMediaInspector.jpegThumbnail(from: p3Image))
        let p3Info = try Self.inspectJPEG(p3Data)
        #expect(p3Info.size == CGSize(width: 600, height: 600))
        #expect(p3Info.colorModel == (kCGImagePropertyColorModelRGB as String))
        #expect(p3Info.profileName?.contains("P3") == true)

        let cmykSpace = try #require(CGColorSpace(name: CGColorSpace.genericCMYK))
        let cmykCtx = try #require(CGContext(
            data: nil,
            width: 400,
            height: 300,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cmykSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ))
        cmykCtx.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        let cmykImage = try #require(cmykCtx.makeImage())
        let cmykData = try #require(AVFoundationMediaInspector.jpegThumbnail(from: cmykImage))
        let cmykInfo = try Self.inspectJPEG(cmykData)
        #expect(cmykInfo.size == CGSize(width: 400, height: 300))
        #expect(cmykInfo.colorModel == (kCGImagePropertyColorModelRGB as String))

        // 6. Corrupt/empty bytes and invalid maxPixelSize return nil cleanly without throwing.
        #expect(AVFoundationMediaInspector.jpegThumbnail(fromData: Data()) == nil)
        #expect(AVFoundationMediaInspector.jpegThumbnail(fromData: Data("not-an-image".utf8)) == nil)
        #expect(AVFoundationMediaInspector.jpegThumbnail(fromData: largeJPEG, maxPixelSize: 0) == nil)
        #expect(AVFoundationMediaInspector.jpegThumbnail(from: directCG, maxPixelSize: 0) == nil)
    }

    @Test
    func inspectsRealMP4VideosEmbeddedMetadataAndRespectsCancellation() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PlayerInspectorVideo-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 1. Small 320x180 video without embedded artwork generates a <= 320px JPEG frame (no upscaling).
        let smallVideoURL = tempDir.appendingPathComponent("small.mp4")
        try await Self.writeMinimalMP4(to: smallVideoURL, size: CGSize(width: 320, height: 180), frameCount: 15, fps: 15)

        let inspector = AVFoundationMediaInspector()
        let smallMeta = try await inspector.inspect(url: smallVideoURL)
        #expect(smallMeta.isVideo == true)
        #expect(smallMeta.duration >= 0.8 && smallMeta.duration <= 1.2)
        let smallThumb = try Self.inspectJPEG(try #require(smallMeta.artworkData))
        #expect(smallThumb.size == CGSize(width: 320, height: 180))

        // 2. Oversized 960x540 video with embedded title + 1200x1200 artwork extracts both and downsamples artwork to 600x600.
        let artFormat = UIGraphicsImageRendererFormat()
        artFormat.scale = 1
        artFormat.opaque = true
        let embeddedArt = UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 1200), format: artFormat)
            .jpegData(withCompressionQuality: 0.9) { ctx in
                UIColor.systemPurple.setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 1200, height: 1200))
            }

        let richVideoURL = tempDir.appendingPathComponent("rich.mp4")
        try await Self.writeMinimalMP4(
            to: richVideoURL,
            size: CGSize(width: 960, height: 540),
            frameCount: 15,
            fps: 15,
            embeddedTitle: "Keynote Demo",
            embeddedArtworkJPEG: embeddedArt
        )
        let richMeta = try await inspector.inspect(url: richVideoURL)
        #expect(richMeta.isVideo == true)
        #expect(richMeta.title == "Keynote Demo")
        let richArt = try Self.inspectJPEG(try #require(richMeta.artworkData))
        #expect(richArt.size == CGSize(width: 600, height: 600))

        // 3. Pre-cancelled task throws CancellationError instead of returning corrupted metadata.
        let cancelledTask = Task {
            try await withTaskCancellationHandler {
                try await Task.sleep(for: .milliseconds(20))
                return try await inspector.inspect(url: smallVideoURL)
            } onCancel: {}
        }
        cancelledTask.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await cancelledTask.value
        }
    }

    private struct JPEGInfo {
        let size: CGSize
        let colorModel: String?
        let profileName: String?
    }

    private static func inspectJPEG(_ data: Data) throws -> JPEGInfo {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        #expect(CGImageSourceGetType(source) == (UTType.jpeg.identifier as CFString))
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        let w = try #require(props[kCGImagePropertyPixelWidth] as? CGFloat)
        let h = try #require(props[kCGImagePropertyPixelHeight] as? CGFloat)
        let colorModel = props[kCGImagePropertyColorModel] as? String
        let profileName = props[kCGImagePropertyProfileName] as? String
        return JPEGInfo(size: CGSize(width: w, height: h), colorModel: colorModel, profileName: profileName)
    }

    private static func writeMinimalMP4(
        to url: URL,
        size: CGSize,
        frameCount: Int,
        fps: Int32,
        embeddedTitle: String? = nil,
        embeddedArtworkJPEG: Data? = nil
    ) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        var metadataItems: [AVMetadataItem] = []
        if let embeddedTitle {
            let titleItem = AVMutableMetadataItem()
            titleItem.identifier = .commonIdentifierTitle
            titleItem.value = embeddedTitle as NSString
            metadataItems.append(titleItem)
        }
        if let embeddedArtworkJPEG {
            let artItem = AVMutableMetadataItem()
            artItem.identifier = .commonIdentifierArtwork
            artItem.dataType = kCMMetadataBaseDataType_JPEG as String
            artItem.value = embeddedArtworkJPEG as NSData
            metadataItems.append(artItem)
        }
        writer.metadata = metadataItems

        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height)
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: Int(size.width),
                kCVPixelBufferHeightKey as String: Int(size.height)
            ]
        )
        writer.add(input)
        guard writer.startWriting() else {
            throw writer.error ?? MediaInspectionError.unplayable(url.lastPathComponent)
        }
        writer.startSession(atSourceTime: .zero)

        for frame in 0..<frameCount {
            var waited = 0
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing, waited < 200 else {
                    throw writer.error ?? MediaInspectionError.unplayable(url.lastPathComponent)
                }
                waited += 1
                try await Task.sleep(for: .milliseconds(5))
            }
            var pixelBuffer: CVPixelBuffer?
            CVPixelBufferCreate(
                kCFAllocatorDefault,
                Int(size.width),
                Int(size.height),
                kCVPixelFormatType_32BGRA,
                nil,
                &pixelBuffer
            )
            let buffer = try #require(pixelBuffer)
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                memset(base, 0x80, CVPixelBufferGetBytesPerRow(buffer) * Int(size.height))
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: fps)) else {
                throw writer.error ?? MediaInspectionError.unplayable(url.lastPathComponent)
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        if let error = writer.error {
            throw error
        }
    }

    private static func writeSilentWAV(to url: URL, durationSeconds: Double, sampleRate: UInt32) throws {
        let numChannels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let numSamples = UInt32(Double(sampleRate) * durationSeconds)
        let dataSize = numSamples * UInt32(numChannels) * UInt32(bitsPerSample / 8)
        let byteRate = sampleRate * UInt32(numChannels) * UInt32(bitsPerSample / 8)
        let blockAlign = numChannels * (bitsPerSample / 8)
        let chunkSize = 36 + dataSize

        var data = Data()
        data.append(contentsOf: "RIFF".utf8)
        data.appendLE(chunkSize)
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        data.appendLE(UInt32(16))
        data.appendLE(UInt16(1)) // PCM
        data.appendLE(numChannels)
        data.appendLE(sampleRate)
        data.appendLE(byteRate)
        data.appendLE(blockAlign)
        data.appendLE(bitsPerSample)
        data.append(contentsOf: "data".utf8)
        data.appendLE(dataSize)
        data.append(Data(count: Int(dataSize)))

        try data.write(to: url, options: .atomic)
    }
}

private extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var little = value.littleEndian
        Swift.withUnsafeBytes(of: &little) { append(contentsOf: $0) }
    }
}
