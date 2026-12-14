import SwiftUI
import UIKit

private let imageCache: NSCache<NSURL, UIImage> = {
    let c = NSCache<NSURL, UIImage>()
    c.countLimit = 400
    return c
}()

/// Covers are fetched with the site's Referer and kept in memory.
actor ImageLoader {
    static let shared = ImageLoader()
    private var running: [URL: Task<UIImage?, Never>] = [:]
    private var cache: NSCache<NSURL, UIImage> { imageCache }

    nonisolated func cached(_ url: URL) -> UIImage? { imageCache.object(forKey: url as NSURL) }

    func image(_ url: URL) async -> UIImage? {
        if let img = cache.object(forKey: url as NSURL) { return img }
        if let task = running[url] { return await task.value }
        let task = Task<UIImage?, Never> {
            var req = URLRequest(url: url)
            req.setValue(Prefs.site + "/", forHTTPHeaderField: "Referer")
            req.setValue(Config.userAgent, forHTTPHeaderField: "User-Agent")
            guard let result = try? await URLSession.shared.data(for: req),
                  let img = UIImage(data: result.0) else { return nil }
            return img.preparingForDisplay() ?? img
        }
        running[url] = task
        let img = await task.value
        running[url] = nil
        if let img { cache.setObject(img, forKey: url as NSURL) }
        return img
    }
}

struct RemoteImage: View {
    let url: URL?
    var contentMode: ContentMode = .fill
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color(uiColor: .secondarySystemFill)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
                    .transition(.opacity)
            }
        }
        .task(id: url) {
            guard let url else { image = nil; return }
            if let c = ImageLoader.shared.cached(url) { image = c; return }
            let img = await ImageLoader.shared.image(url)
            withAnimation(.easeOut(duration: 0.2)) { image = img }
        }
    }
}
