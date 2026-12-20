import Foundation
import ImageIO
import UIKit

/// Title covers for the download Live Activity, kept in the app group's
/// shared folder where the widget can read them in full size (the activity's
/// own data is limited to 4 KB, too little for a sharp picture).
///
/// The group is found at run time: tools that install the app themselves
/// (AltStore, SideStore) rename it, adding their team id, and record the new
/// name in the profile installed with the app. Without a group the app falls
/// back to the small picture inside the activity's data.
enum SharedCovers {
    static let baseGroup = "group.io.github.shiniru02.animelib"

    /// The shared folder, or nil when the app was installed without its group.
    static let folder: URL? = {
        let fm = FileManager.default
        for id in candidates() {
            guard let root = fm.containerURL(forSecurityApplicationGroupIdentifier: id) else { continue }
            let dir = root.appendingPathComponent("Covers", isDirectory: true)
            do {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                return dir
            } catch {
                continue
            }
        }
        return nil
    }()

    /// The file name for a title's cover.
    static func fileName(_ slug: String) -> String {
        let safe = slug.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : "-" }
        return String(safe) + ".jpg"
    }

    static func image(named name: String) -> UIImage? {
        guard let url = folder?.appendingPathComponent(name), let data = try? Data(contentsOf: url) else { return nil }
        return picture(data)
    }

    /// The picture read in full at once. UIImage reads it only when it is
    /// drawn: one the widget can't read would leave an empty place there.
    static func picture(_ data: Data) -> UIImage? {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceShouldCacheImmediately: true,
                       kCGImageSourceThumbnailMaxPixelSize: 400] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        return UIImage(cgImage: image)
    }

    /// The picture cut to the size it is shown at, three pixels to a point.
    /// iOS may leave a Live Activity empty when a picture in it is bigger than
    /// its place, however small it is drawn.
    static func fitted(_ image: UIImage, to size: CGSize) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = true
        format.preferredRange = .standard
        let k = max(size.width / image.size.width, size.height / image.size.height)
        let drawn = CGSize(width: image.size.width * k, height: image.size.height * k)
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(x: (size.width - drawn.width) / 2, y: (size.height - drawn.height) / 2,
                                  width: drawn.width, height: drawn.height))
        }
    }

    /// The group names to try: those in the installed profile that start
    /// with ours (shortest first), any other group there, then ours as built.
    private static func candidates() -> [String] {
        let fromProfile = profileGroups()
        var list = fromProfile.filter { $0.hasPrefix(baseGroup) }.sorted { $0.count < $1.count }
        list += fromProfile.filter { !$0.hasPrefix(baseGroup) }
        if !list.contains(baseGroup) { list.append(baseGroup) }
        return list
    }

    /// App groups granted in embedded.mobileprovision (a signed property list).
    private static func profileGroups() -> [String] {
        profile(of: .main)?["com.apple.security.application-groups"] as? [String] ?? []
    }

    /// The entitlements in a bundle's embedded.mobileprovision.
    static func profile(of bundle: Bundle) -> [String: Any]? {
        guard let url = bundle.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex)
        else { return nil }
        let xml = data.subdata(in: start.lowerBound..<end.upperBound)
        let plist = try? PropertyListSerialization.propertyList(from: xml, format: nil) as? [String: Any]
        return plist?["Entitlements"] as? [String: Any]
    }
}
