import ImageIO
import UIKit

/// Loads small previews. A share button only gets about 120 MB of memory, so previews are
/// shrunk while decoding and only a few load at once.
actor Thumbnails {
    static let shared = Thumbnails()

    /// A profile can show hundreds, so only the last 40 MB or so stay.
    private let cache: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.totalCostLimit = 40 << 20
        return cache
    }()
    private var running = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func image(for url: URL, page: URL?) async -> UIImage? {
        if let image = cache.object(forKey: url as NSURL) { return image }
        await takeTurn()
        defer { endTurn() }
        if Task.isCancelled { return nil }

        let request = PictureSaver.request(for: url, page: page)
        guard let (file, _) = try? await URLSession.shared.download(for: request) else { return nil }
        defer { try? FileManager.default.removeItem(at: file) }
        guard let image = Self.shrink(file) else { return nil }
        let bytes = (image.cgImage?.bytesPerRow ?? 0) * (image.cgImage?.height ?? 0)
        cache.setObject(image, forKey: url as NSURL, cost: bytes)
        return image
    }

    private static func shrink(_ file: URL) -> UIImage? {
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 400,
        ] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        return UIImage(cgImage: image)
    }

    private func takeTurn() async {
        if running < 4 {
            running += 1
        } else {
            await withCheckedContinuation { waiting.append($0) }
        }
    }

    /// Hands the turn straight to the next in line, or frees it.
    private func endTurn() {
        if waiting.isEmpty { running -= 1 } else { waiting.removeFirst().resume() }
    }
}
