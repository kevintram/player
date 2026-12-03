import UIKit

@MainActor
final class ArtworkLoader {
    private let fileStore: any FileStoreProtocol
    private let cache = NSCache<NSString, UIImage>()
    private var inFlightTasks: [String: Task<UIImage?, Never>] = [:]
    private var missingFilenames = Set<String>()

    init(fileStore: any FileStoreProtocol) {
        self.fileStore = fileStore
        cache.countLimit = 120
        cache.totalCostLimit = 64 * 1024 * 1024 // 64 MB decoded pixel budget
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
        missingFilenames.remove(filename)
    }
}
