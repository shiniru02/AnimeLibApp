import CryptoKit
import Foundation
import Observation
import Security

struct Token: Codable {
    var accessToken: String
    var refreshToken: String?
    var expiresIn: Double
    var obtained: Date

    var isExpired: Bool {
        expiresIn > 0 && Date() >= obtained.addingTimeInterval(expiresIn - 120)
    }

    init?(_ j: JSON) {
        let d = j["access_token"].isNull ? j.data : j
        guard let access = d["access_token"].string else { return nil }
        accessToken = access
        refreshToken = d["refresh_token"].string
        expiresIn = d["expires_in"].double ?? 0
        obtained = Date()
    }
}

/// Sign-in through lib.social, the same OAuth flow (with PKCE) the website uses.
/// The user types the password on the real login page; the app only catches the code.
@MainActor
@Observable
final class Auth {
    static let shared = Auth()

    private(set) var token: Token?
    private(set) var userId: Int?
    private(set) var username: String?
    var isLoggedIn: Bool { token != nil }

    @ObservationIgnored private var refreshTask: Task<Void, Error>?

    private init() {
        token = Keychain.load()
        userId = UserDefaults.standard.object(forKey: "userId") as? Int
        username = UserDefaults.standard.string(forKey: "username")
        #if DEBUG
        // UI tests: an account that is only here, nothing kept of it.
        if API.fixtures, ProcessInfo.processInfo.arguments.contains("-UITestLists") {
            token = (try? JSON.parse(Data(#"{"access_token": "test"}"#.utf8))).flatMap(Token.init)
            userId = 1
        }
        #endif
    }

    func accessToken() async -> String? {
        if let t = token, t.isExpired, t.refreshToken != nil {
            try? await refresh()
        }
        return token?.accessToken
    }

    func refresh() async throws {
        if let refreshTask { return try await refreshTask.value }
        guard let rt = token?.refreshToken else { throw APIError(status: 0, message: "Нет токена") }
        let task = Task { try await self.performRefresh(rt) }
        refreshTask = task
        defer { refreshTask = nil }
        try await task.value
    }

    private func performRefresh(_ refreshToken: String) async throws {
        log("Обновляю токен")
        do {
            let json = try await API.shared.call("/auth/oauth/token", method: "POST", body: [
                "grant_type": "refresh_token",
                "client_id": Config.clientId,
                "refresh_token": refreshToken,
                "scope": "",
            ], auth: false)
            guard let t = Token(json) else { throw APIError(status: 0, message: "Сервер не вернул токен") }
            save(t)
        } catch let e as APIError where e.status == 400 || e.status == 401 {
            log("Токен больше не действует, нужен новый вход")
            logout()
            throw e
        }
    }

    // MARK: OAuth

    struct Pending {
        let verifier: String
        let state: String
        let url: URL
    }

    nonisolated static func startLogin() -> Pending {
        let verifier = Self.randomURLSafe(64)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        let state = Self.randomURLSafe(24)
        var c = URLComponents(string: Config.authHost + "/auth/oauth/authorize")!
        c.queryItems = [
            URLQueryItem(name: "scope", value: ""),
            URLQueryItem(name: "client_id", value: Config.clientId),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: Config.redirectURI),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "iframe", value: "false"),
        ]
        return Pending(verifier: verifier, state: state, url: c.url!)
    }

    func finishLogin(code: String, pending: Pending) async throws {
        log("Получен код входа, меняю на токен")
        let json = try await API.shared.call("/auth/oauth/token", method: "POST", body: [
            "grant_type": "authorization_code",
            "client_id": Config.clientId,
            "redirect_uri": Config.redirectURI,
            "code_verifier": pending.verifier,
            "code": code,
        ], auth: false)
        guard let t = Token(json) else { throw APIError(status: 0, message: "Сервер не вернул токен") }
        API.shared.forgetEpisodes()
        save(t)
        do {
            let me = try await API.shared.me()
            userId = me.id
            username = me.name
            UserDefaults.standard.set(me.id, forKey: "userId")
            UserDefaults.standard.set(me.name, forKey: "username")
            log("Вход выполнен: \(me.name)")
        } catch {
            log("Не удалось получить профиль: \(error.localizedDescription)")
        }
    }

    func ensureUser() async {
        guard isLoggedIn, userId == nil else { return }
        if let me = try? await API.shared.me() {
            userId = me.id
            username = me.name
            UserDefaults.standard.set(me.id, forKey: "userId")
            UserDefaults.standard.set(me.name, forKey: "username")
        }
    }

    func logout() {
        API.shared.forgetEpisodes()
        API.shared.keptAnswers.clear()
        token = nil
        userId = nil
        username = nil
        Keychain.delete()
        UserDefaults.standard.removeObject(forKey: "userId")
        UserDefaults.standard.removeObject(forKey: "username")
    }

    func restoreSession(token: Token?, userId: Int?, username: String?) {
        if let token {
            self.token = token
            Keychain.save(token)
        }
        if let userId {
            self.userId = userId
            UserDefaults.standard.set(userId, forKey: "userId")
        }
        if let username {
            self.username = username
            UserDefaults.standard.set(username, forKey: "username")
        }
    }

    private func save(_ t: Token) {
        var t = t
        if t.refreshToken == nil { t.refreshToken = token?.refreshToken }
        token = t
        Keychain.save(t)
    }

    private nonisolated static func randomURLSafe(_ bytes: Int) -> String {
        var b = [UInt8](repeating: 0, count: bytes)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes, &b)
        return Data(b).base64URL
    }
}

extension Data {
    var base64URL: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

enum Keychain {
    private static let account = "lib.social.token"
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Bundle.main.bundleIdentifier ?? "AnimeLib",
         kSecAttrAccount as String: account]
    }

    static func save(_ token: Token) {
        guard let data = try? JSONEncoder().encode(token) else { return }
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    static func load() -> Token? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return try? JSONDecoder().decode(Token.self, from: data)
    }

    static func delete() {
        SecItemDelete(query as CFDictionary)
    }

    /// A small value kept in the keychain, which outlives a reinstall
    /// (the app's own settings go with it).
    static func setValue(_ data: Data?, for key: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: Bundle.main.bundleIdentifier ?? "AnimeLib",
                                kSecAttrAccount as String: key]
        SecItemDelete(q as CFDictionary)
        guard let data else { return }
        var add = q
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    static func value(for key: String) -> Data? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: Bundle.main.bundleIdentifier ?? "AnimeLib",
                                kSecAttrAccount as String: key,
                                kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess else { return nil }
        return out as? Data
    }
}
