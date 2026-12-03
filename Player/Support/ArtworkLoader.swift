import UIKit

@MainActor
final class ArtworkLoader {
    struct AmbientBackdrop: Sendable {
        let image: UIImage
        let luminance: CGFloat
    }

    private final class BackdropBox {
        let value: AmbientBackdrop
        init(_ value: AmbientBackdrop) { self.value = value }
    }

    private let fileStore: any FileStoreProtocol
    private let cache = NSCache<NSString, UIImage>()
    private let backdropCache = NSCache<NSString, BackdropBox>()
    private var inFlightTasks: [String: Task<UIImage?, Never>] = [:]
    private var missingFilenames = Set<String>()

    init(fileStore: any FileStoreProtocol) {
        self.fileStore = fileStore
        cache.countLimit = 120
        cache.totalCostLimit = 64 * 1024 * 1024 // 64 MB decoded pixel budget
        backdropCache.countLimit = 40
        backdropCache.totalCostLimit = 4 * 1024 * 1024
    }

    func cachedBackdrop(for filename: String) -> AmbientBackdrop? {
        backdropCache.object(forKey: filename as NSString)?.value
    }

    func storeBackdrop(_ backdrop: AmbientBackdrop, for filename: String) {
        let img = backdrop.image
        let cost = Int(img.size.width * img.scale * img.size.height * img.scale * 4)
        backdropCache.setObject(BackdropBox(backdrop), forKey: filename as NSString, cost: max(cost, 1))
    }

    func cachedImage(for filename: String) -> UIImage? {
        cache.object(forKey: filename as NSString)
    }

    func isKnownMissing(filename: String) -> Bool {
        missingFilenames.contains(filename)
    }

    func loadImage(for filename: String) async -> UIImage? {
        if let cached = cache.object(forKey: filename as NSString) {
            return cached
        }
        if missingFilenames.contains(filename) {
            return nil
        }
        if let existingTask = inFlightTasks[filename] {
            return await existingTask.value
        }

        let url = fileStore.artworkURL(for: filename)
        let task = Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let data = try? Data(contentsOf: url),
                  let image = UIImage(data: data) else {
                return nil
            }
            return await image.byPreparingForDisplay() ?? image
        }
        inFlightTasks[filename] = task

        let image = await task.value
        inFlightTasks.removeValue(forKey: filename)

        if let image {
            let cost = Int(image.size.width * image.scale * image.size.height * image.scale * 4)
            cache.setObject(image, forKey: filename as NSString, cost: max(cost, 1))
        } else {
            missingFilenames.insert(filename)
        }
        return image
    }

    func evict(filename: String) {
        cache.removeObject(forKey: filename as NSString)
        backdropCache.removeObject(forKey: filename as NSString)
        missingFilenames.remove(filename)
    }
}
