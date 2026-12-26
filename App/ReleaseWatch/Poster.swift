import ImageIO
import SwiftUI

/// A movie's poster, or a placeholder of the same size.
struct Poster: View {
    let url: URL?
    let width: CGFloat
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            if let image {
                Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fill)
            } else {
                Rectangle().fill(.quaternary)
                Image(systemName: "film").foregroundStyle(.secondary)
            }
        }
        .frame(width: width, height: width * 1.5)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .accessibilityHidden(true)
        .task(id: url) {
            guard let url else { return image = nil }
            image = await Posters.shared.image(at: url)
        }
    }
}

/// Decodes away from the main thread, at display size, and once per poster however many rows show it.
private actor Posters {
    static let shared = Posters()
    private let cache = NSCache<NSURL, CGImage>()
    private var loading: [URL: Task<CGImage?, Never>] = [:]

    init() { cache.countLimit = 300 }

    func image(at url: URL) async -> CGImage? {
        if let image = cache.object(forKey: url as NSURL) { return image }
        if let task = loading[url] { return await task.value }
        let task = Task<CGImage?, Never>.detached {
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  let source = CGImageSourceCreateWithData(data as CFData, nil)
            else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: 222,
            ] as CFDictionary)
        }
        loading[url] = task
        let image = await task.value
        loading[url] = nil
        if let image { cache.setObject(image, forKey: url as NSURL) }
        return image
    }
}
