import SwiftUI
import UIKit

private let imageCache: NSCache<NSURL, UIImage> = {
    let c = NSCache<NSURL, UIImage>()
    // By size, not count: full covers are ~1.3 MB each once decoded.
    c.totalCostLimit = 160 * 1024 * 1024
    return c
}()

private let imageSession: URLSession = {
    let cfg = URLSessionConfiguration.default
    cfg.timeoutIntervalForRequest = 12
    cfg.timeoutIntervalForResource = 20
    cfg.httpMaximumConnectionsPerHost = 6
    cfg.urlCache = URLCache(memoryCapacity: 32 * 1024 * 1024, diskCapacity: 150 * 1024 * 1024)
    cfg.requestCachePolicy = .returnCacheDataElseLoad
    return URLSession(configuration: cfg)
}()

/// Covers are fetched with the site's Referer and kept in memory + disk URLCache.
actor ImageLoader {
    static let shared = ImageLoader()
    private var running: [URL: Task<UIImage?, Never>] = [:]
    private var cache: NSCache<NSURL, UIImage> { imageCache }

    nonisolated func cached(_ url: URL) -> UIImage? { imageCache.object(forKey: url as NSURL) }

    func image(_ url: URL) async -> UIImage? {
        if let img = cache.object(forKey: url as NSURL) { return img }
        if let task = running[url] { return await task.value }
        // Off the actor: covers are made ready for the screen side by side,
        // not one after another while the rest of a scrolled row waits.
        let task = Task<UIImage?, Never>.detached(priority: .userInitiated) {
            var req = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 12)
            req.setValue(Prefs.site + "/", forHTTPHeaderField: "Referer")
            req.setValue(Config.userAgent, forHTTPHeaderField: "User-Agent")
            for attempt in 0..<3 {
                if Task.isCancelled { return nil }
                do {
                    let (data, resp) = try await imageSession.data(for: req)
                    if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                        if attempt < 2, [429, 500, 502, 503, 504].contains(http.statusCode) {
                            try? await Task.sleep(nanoseconds: UInt64(attempt + 1) * 500_000_000)
                            continue
                        }
                        return nil
                    }
                    if let img = UIImage(data: data) {
                        return img.preparingForDisplay() ?? img
                    }
                    return nil
                } catch {
                    if attempt < 2 {
                        try? await Task.sleep(nanoseconds: UInt64(attempt + 1) * 400_000_000)
                    }
                }
            }
            return nil
        }
        running[url] = task
        let img = await task.value
        running[url] = nil
        if let img {
            let cost = Int(img.size.width * img.scale * img.size.height * img.scale * 4)
            cache.setObject(img, forKey: url as NSURL, cost: cost)
        }
        return img
    }
}

struct RemoteImage: View {
    let url: URL?
    var contentMode: ContentMode = .fill
    @State private var image: UIImage?
    @State private var retryTrigger = 0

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
        .task(id: "\(url?.absoluteString ?? "")-\(retryTrigger)") {
            guard let url else { image = nil; return }
            if let c = ImageLoader.shared.cached(url) { image = c; return }
            let img = await ImageLoader.shared.image(url)
            if let img {
                withAnimation(.easeOut(duration: 0.2)) { image = img }
            }
        }
        .onAppear {
            if url != nil, image == nil { retryTrigger += 1 }
        }
    }
}
