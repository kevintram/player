import ImageIO
import UIKit

@MainActor
final class ArtworkLoader {
    enum SizeBucket: String, CaseIterable, Sendable {
        case thumbnail
        case large

        var maxPixelSize: Int {
            switch self {
            case .thumbnail: return 240 // Covers 52pt @3x (156px) cleanly even for 16:9 video aspect-fill
            case .large: return 600
            }
        }
    }

    struct AmbientBackdrop: Sendable {
        let image: UIImage
        let luminance: CGFloat
    }

    private final class BackdropBox {
        let value: AmbientBackdrop
        init(_ value: AmbientBackdrop) { self.value = value }
    }

    private struct InFlightEntry {
        let token: UUID
        let generation: UInt64
        let task: Task<UIImage?, Never>
        var isPrefetchOnly: Bool
    }

    private let fileStore: any FileStoreProtocol
    private let cache = NSCache<NSString, UIImage>()
    private let backdropCache = NSCache<NSString, BackdropBox>()
    private var inFlight: [String: InFlightEntry] = [:]
    private var evictionGenerations: [String: UInt64] = [:]
    private var missingFilenames = Set<String>()

    init(fileStore: any FileStoreProtocol) {
        self.fileStore = fileStore
        cache.countLimit = 400
        cache.totalCostLimit = 64 * 1024 * 1024 // 64 MB decoded pixel budget
        backdropCache.countLimit = 40
        backdropCache.totalCostLimit = 4 * 1024 * 1024
    }

    private static func cacheKey(for filename: String, bucket: SizeBucket) -> String {
        "\(bucket.rawValue):\(filename)"
    }

    func cachedBackdrop(for filename: String) -> AmbientBackdrop? {
        backdropCache.object(forKey: filename as NSString)?.value
    }

    func storeBackdrop(_ backdrop: AmbientBackdrop, for filename: String) {
        let cost = Self.decodedByteCost(of: backdrop.image)
        backdropCache.setObject(BackdropBox(backdrop), forKey: filename as NSString, cost: cost)
    }

    func cachedImage(for filename: String, bucket: SizeBucket = .large) -> UIImage? {
        let key = Self.cacheKey(for: filename, bucket: bucket)
        return cache.object(forKey: key as NSString)
    }

    func isKnownMissing(filename: String) -> Bool {
        missingFilenames.contains(filename)
    }

    func loadImage(for filename: String, bucket: SizeBucket = .large) async -> UIImage? {
        let key = Self.cacheKey(for: filename, bucket: bucket)
        if let cached = cache.object(forKey: key as NSString) {
            return cached
        }
        if missingFilenames.contains(filename) {
            return nil
        }

        // Adopt any in-flight decode (including a prefetch task, promoting it so cancelPrefetch won't cancel it).
        if var existing = inFlight[key] {
            if existing.isPrefetchOnly {
                existing.isPrefetchOnly = false
                inFlight[key] = existing
            }
            return await existing.task.value
        }

        let entry = startDecode(filename: filename, bucket: bucket, key: key, isPrefetchOnly: false)
        return await entry.task.value
    }

    func prefetch(filenames: [String], bucket: SizeBucket = .thumbnail) {
        for filename in filenames {
            let key = Self.cacheKey(for: filename, bucket: bucket)
            if cache.object(forKey: key as NSString) != nil
                || missingFilenames.contains(filename)
                || inFlight[key] != nil {
                continue
            }
            _ = startDecode(filename: filename, bucket: bucket, key: key, isPrefetchOnly: true)
        }
    }

    func cancelPrefetch(filenames: [String], bucket: SizeBucket = .thumbnail) {
        for filename in filenames {
            let key = Self.cacheKey(for: filename, bucket: bucket)
            guard let entry = inFlight[key], entry.isPrefetchOnly else { continue }
            inFlight.removeValue(forKey: key)
            entry.task.cancel()
        }
    }

    func evict(filename: String) {
        evictionGenerations[filename, default: 0] &+= 1
        for bucket in SizeBucket.allCases {
            let key = Self.cacheKey(for: filename, bucket: bucket)
            cache.removeObject(forKey: key as NSString)
            if let entry = inFlight.removeValue(forKey: key) {
                entry.task.cancel()
            }
        }
        backdropCache.removeObject(forKey: filename as NSString)
        missingFilenames.remove(filename)
    }

    private func startDecode(
        filename: String,
        bucket: SizeBucket,
        key: String,
        isPrefetchOnly: Bool
    ) -> InFlightEntry {
        let token = UUID()
        let generation = evictionGenerations[filename, default: 0]
        let url = fileStore.artworkURL(for: filename)
        let maxPixels = bucket.maxPixelSize
        let priority: TaskPriority = isPrefetchOnly ? .utility : .userInitiated

        let decodeTask = Task.detached(priority: priority) { () -> UIImage? in
            guard !Task.isCancelled else { return nil }
            return Self.decodeThumbnail(at: url, maxPixelSize: maxPixels)
        }

        let entry = InFlightEntry(
            token: token,
            generation: generation,
            task: decodeTask,
            isPrefetchOnly: isPrefetchOnly
        )
        inFlight[key] = entry

        Task { @MainActor [weak self] in
            let image = await decodeTask.value
            guard let self else { return }
            if self.inFlight[key]?.token == token {
                self.inFlight.removeValue(forKey: key)
            }
            // Ignore completions that were cancelled or invalidated by an intervening evict().
            guard !decodeTask.isCancelled,
                  self.evictionGenerations[filename, default: 0] == generation else {
                return
            }
            if let image {
                self.cache.setObject(image, forKey: key as NSString, cost: Self.decodedByteCost(of: image))
            } else {
                self.missingFilenames.insert(filename)
            }
        }

        return entry
    }

    private nonisolated static func decodeThumbnail(at url: URL, maxPixelSize: Int) -> UIImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
            return nil
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cgImage, scale: 1, orientation: .up)
    }

    private static func decodedByteCost(of image: UIImage) -> Int {
        if let cgImage = image.cgImage {
            return max(cgImage.bytesPerRow * cgImage.height, 1)
        }
        let pixels = Int(image.size.width * image.scale * image.size.height * image.scale * 4)
        return max(pixels, 1)
    }
}
