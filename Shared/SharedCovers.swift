import Foundation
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
        guard let url = folder?.appendingPathComponent(name) else { return nil }
        return UIImage(contentsOfFile: url.path)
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
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex)
        else { return [] }
        let xml = data.subdata(in: start.lowerBound..<end.upperBound)
        guard let plist = try? PropertyListSerialization.propertyList(from: xml, format: nil) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any],
              let groups = entitlements["com.apple.security.application-groups"] as? [String]
        else { return [] }
        return groups
    }
}
