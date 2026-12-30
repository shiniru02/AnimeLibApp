import Foundation
import UIKit

enum Config {
    /// AnimeLib in the *LIB family of sites.
    static let siteId = 5
    static let apiHosts = [
        "https://api.cdnlibs.org",
        "https://api2.mangalib.me",
        "https://api.imglib.info",
        "https://hapi.hentaicdn.org",
    ]
    static let authHost = "https://auth.lib.social"
    /// OAuth client of the website. The callback page is never opened:
    /// the login screen catches the redirect before it loads.
    static let clientId = "1"
    static let redirectURI = "https://mangalib.org/ru/front/auth/oauth/callback"
    /// The site that starts the sign-in; lib.social uses it to recognise the app.
    static let authReferer = "https://mangalib.org/"
    static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    /// Used when /constants does not answer.
    static let fallbackVideoServers: [VideoServer] = [
        VideoServer(id: "main", url: "https://video1.cdnlibs.org/.%D0%B0s/"),
        VideoServer(id: "secondary_1", url: "https://video2.cdnlibs.org/"),
        VideoServer(id: "secondary_2", url: "https://video1.imglib.info/"),
    ]

    static let kikuClientId = "kiku_app_o5d6fJm8xNdKNI_wSPuOVA"
    static let kikuRedirectURI = "animelib://kiku-auth"
    static let kikuCallbackScheme = "animelib"
    static let kikuAuthorizeURL = "https://kiku.moe/oauth/authorize"
    static let kikuTokenURL = "https://kiku.moe/api/v1/oauth/token"
    static let kikuRevokeURL = "https://kiku.moe/api/v1/oauth/revoke"
    static let kikuAPIBase = "https://kiku.moe/api/v1"
    static let kikuScope = "profile:read list:read list:write"
}

/// Settings. Views bind to the same keys with @AppStorage.
enum Prefs {
    enum Key {
        static let apiHost = "apiHost"
        static let site = "site"
        static let quality = "quality"
        static let translationType = "translationType"
        static let skipOpening = "skipOpening"
        static let markViewed = "markViewed"
        static let subtitles = "subtitles"
        static let autoNext = "autoNext"
        static let pip = "pip"
        static let skipEnding = "skipEnding"
        /// The ending is skipped to the very end of the video, with what comes after it.
        static let endingToEnd = "endingToEnd"
        static let skipRecap = "skipRecap"
        static let detectSkips = "detectSkips"
        static let detectSkipsCellular = "detectSkipsCellular"
        static let startTab = "startTab"
        static let kikuScrobble = "kikuScrobble"
        /// Covers per row in the grids, upright and on its side; 0 = as fits.
        static let gridColumnsPortrait = "gridColumnsPortrait"
        static let gridColumnsLandscape = "gridColumnsLandscape"
        /// 18+ titles in the feed (on by default).
        static let feedAdult = "feedAdult"
        /// Downloaded episodes are deleted once watched (off by default).
        static let deleteWatchedDownloads = "deleteWatchedDownloads"
        /// Test builds (GitHub pre-releases) are offered too (off by default).
        static let betaUpdates = "betaUpdates"
    }

    static var deleteWatchedDownloads: Bool { UserDefaults.standard.bool(forKey: Key.deleteWatchedDownloads) }

    static var feedAdult: Bool { UserDefaults.standard.object(forKey: Key.feedAdult) as? Bool ?? true }

    /// A title's favourite dub: the one starred in its dub list; none without a star.
    @MainActor
    static func favoriteDub(for slug: String) -> Int? { Store.shared.favorite(for: slug) }

    static let defaultSite = "https://animelib.org"

    static var apiHost: String {
        let v = UserDefaults.standard.string(forKey: Key.apiHost) ?? ""
        return v.isEmpty ? Config.apiHosts[0] : v
    }

    static var site: String {
        var v = (UserDefaults.standard.string(forKey: Key.site) ?? "").trimmingCharacters(in: .whitespaces)
        if v.isEmpty { v = defaultSite }
        if !v.hasPrefix("http") { v = "https://" + v }
        while v.hasSuffix("/") { v.removeLast() }
        return v
    }

    /// Highest quality to pick, 0 = the best there is.
    static var quality: Int { UserDefaults.standard.integer(forKey: Key.quality) }

    /// The quality streamed: «Авто» is at most 1080p on a phone, where 4K
    /// looks the same and only takes longer to start and to buffer.
    @MainActor static var streamQuality: Int {
        quality == 0 && UIDevice.current.userInterfaceIdiom == .phone ? 1080 : quality
    }

    /// 0 = any, 1 = subtitles, 2 = voice-over (ids used by the API).
    /// Voice-over first for a title watched for the first time; after that
    /// the team picked for the title decides. (The setting was removed.)
    static var translationType: Int { 2 }

    static var skipOpening: Bool { UserDefaults.standard.object(forKey: Key.skipOpening) as? Bool ?? true }
    static var skipEnding: Bool { UserDefaults.standard.bool(forKey: Key.skipEnding) }
    static var endingToEnd: Bool { UserDefaults.standard.bool(forKey: Key.endingToEnd) }
    static var skipRecap: Bool { UserDefaults.standard.bool(forKey: Key.skipRecap) }
    /// What the bases don't have is found by sound: on unless turned off
    /// (2.57.2). Only a switch moved by hand is kept, so an old "off" is one.
    static var detectSkips: Bool { UserDefaults.standard.object(forKey: Key.detectSkips) as? Bool ?? true }
    /// The same over mobile data (it reads a few minutes of sound per episode).
    static var detectSkipsCellular: Bool { UserDefaults.standard.bool(forKey: Key.detectSkipsCellular) }
    static var markViewed: Bool { UserDefaults.standard.object(forKey: Key.markViewed) as? Bool ?? true }
    /// Site subtitle files are drawn when a version has them, unless turned off in the player.
    static var subtitles: Bool { UserDefaults.standard.object(forKey: Key.subtitles) as? Bool ?? true }
    static var autoNext: Bool { UserDefaults.standard.object(forKey: Key.autoNext) as? Bool ?? true }
    /// Picture in picture when leaving the app (on unless turned off).
    static var pip: Bool { UserDefaults.standard.object(forKey: Key.pip) as? Bool ?? true }
    /// The tab the app opens on (the feed unless changed in Settings).
    static var startTab: AppTab {
        let raw = UserDefaults.standard.string(forKey: Key.startTab) ?? ""
        return AppTab.startChoices.first { $0.rawValue == raw } ?? .feed
    }
    /// Automatically mark watched episodes in Kiku when connected (on by default).
    static var kikuScrobble: Bool { UserDefaults.standard.object(forKey: Key.kikuScrobble) as? Bool ?? true }
}
