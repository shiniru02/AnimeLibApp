import AuthenticationServices
import CryptoKit
import Foundation
import Observation

/// The Google sign-in's keys.
struct GoogleToken: Codable, Equatable, Sendable {
    var access: String
    var refresh: String
    var expires: Date

    /// Renewed a little ahead, so it never runs out on the way.
    func isFresh(at now: Date = Date()) -> Bool { now < expires.addingTimeInterval(-120) }

    /// The answer of the token page. A renewal usually carries no refresh
    /// token: the old one goes on.
    static func parse(_ data: Data, keeping old: String?, now: Date = Date()) -> GoogleToken? {
        guard let j = try? JSON.parse(data), let access = j["access_token"].string,
              let refresh = j["refresh_token"].string ?? old else { return nil }
        return GoogleToken(access: access, refresh: refresh,
                           expires: now.addingTimeInterval(j["expires_in"].double ?? 3600))
    }
}

struct DriveError: LocalizedError {
    let status: Int
    let message: String
    var errorDescription: String? { message }
}

/// The OAuth client made in Google Cloud (type iOS, so it has no secret).
/// Its ID is in Info.plist («GoogleClientID», set in project.yml) or, while
/// there is none, pasted in the settings.
enum GoogleClient {
    static let pastedKey = "googleClientID"
    private static let suffix = ".apps.googleusercontent.com"

    static var builtIn: String? { valid(Bundle.main.object(forInfoDictionaryKey: "GoogleClientID") as? String) }
    static var id: String? { builtIn ?? valid(UserDefaults.standard.string(forKey: pastedKey)) }

    static func valid(_ s: String?) -> String? {
        let id = (s ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return id.hasSuffix(suffix) && id.count > suffix.count ? id : nil
    }

    /// Where Google returns to: the ID read backwards, as it asks of iOS apps.
    static func scheme(_ id: String) -> String { "com.googleusercontent.apps." + id.dropLast(suffix.count) }
    static func redirect(_ id: String) -> String { scheme(id) + ":/oauth2redirect" }
}

/// Sign-in to Google for the app's own hidden folder on the user's Drive.
/// The app sees only that folder, none of the user's files.
@MainActor
@Observable
final class GoogleAuth {
    static let shared = GoogleAuth()

    typealias Send = @Sendable (URLRequest) async throws -> (Data, Int)
    nonisolated static let network: Send = { req in
        let (data, response) = try await URLSession.shared.data(for: req)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    nonisolated private static let keychainKey = "google.drive.token"
    nonisolated private static let scope = "https://www.googleapis.com/auth/drive.appdata"

    private(set) var token: GoogleToken?
    private(set) var isAuthorizing = false
    /// Google no longer takes the sign-in (taken back, or ran out).
    private(set) var needsSignIn = false
    var isConnected: Bool { token != nil }

    @ObservationIgnored private let send: Send
    @ObservationIgnored private let keep: (GoogleToken?) -> Void
    @ObservationIgnored private let client: () -> String?
    @ObservationIgnored private var renewing: Task<GoogleToken, Error>?
    @ObservationIgnored private var session: ASWebAuthenticationSession?
    @ObservationIgnored private var anchor: SignInAnchor?

    private convenience init() {
        self.init(token: Keychain.value(for: Self.keychainKey).flatMap { try? JSONDecoder().decode(GoogleToken.self, from: $0) },
                  client: { GoogleClient.id }, send: Self.network,
                  keep: { Keychain.setValue($0.flatMap { try? JSONEncoder().encode($0) }, for: Self.keychainKey) })
    }

    init(token: GoogleToken?, client: @escaping () -> String?, send: @escaping Send, keep: @escaping (GoogleToken?) -> Void) {
        self.token = token
        self.client = client
        self.send = send
        self.keep = keep
    }

    /// False when the user closed the sign-in page.
    func connect() async throws -> Bool {
        guard !isAuthorizing else { return false }
        guard let id = client() else { throw DriveError(status: 0, message: "Не указан Client ID приложения в Google") }
        isAuthorizing = true
        defer { isAuthorizing = false; session = nil; anchor = nil }
        let verifier = Self.random(64), state = Self.random(24)
        var page = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        page.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: id),
            URLQueryItem(name: "redirect_uri", value: GoogleClient.redirect(id)),
            URLQueryItem(name: "scope", value: Self.scope),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: Data(SHA256.hash(data: Data(verifier.utf8))).base64URL),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
        ]
        let back: URL
        do {
            back = try await open(page.url!, scheme: GoogleClient.scheme(id))
        } catch let e as ASWebAuthenticationSessionError where e.code == .canceledLogin {
            return false
        }
        let code = try Self.code(from: back, state: state)
        let (data, status) = try await send(Self.form([
            ("grant_type", "authorization_code"), ("client_id", id), ("redirect_uri", GoogleClient.redirect(id)),
            ("code_verifier", verifier), ("code", code),
        ]))
        guard status == 200, let t = GoogleToken.parse(data, keeping: nil) else {
            throw DriveError(status: status, message: "Google не дал доступ (\(Self.reason(data, status)))")
        }
        set(t)
        log("Google Drive: вход выполнен")
        return true
    }

    /// A working key, renewed when it ran out. Asked for several times at
    /// once, it is renewed once.
    func access(refused: String? = nil) async throws -> String {
        guard let t = token else { throw DriveError(status: 401, message: "Нужен вход в Google") }
        if t.isFresh(), t.access != refused { return t.access }
        if let renewing { return try await renewing.value.access }
        let task = Task { try await renew(t) }
        renewing = task
        defer { renewing = nil }
        return try await task.value.access
    }

    private func renew(_ old: GoogleToken) async throws -> GoogleToken {
        guard let id = client() else { throw DriveError(status: 0, message: "Не указан Client ID приложения в Google") }
        let (data, status) = try await send(Self.form([
            ("grant_type", "refresh_token"), ("client_id", id), ("refresh_token", old.refresh),
        ]))
        // Signed out meanwhile: the answer is nobody's.
        guard token?.refresh == old.refresh else { throw CancellationError() }
        if status == 200, let t = GoogleToken.parse(data, keeping: old.refresh) {
            set(t)
            return t
        }
        // Only Google's plain refusal ends the sign-in; a fault of the
        // network or the server does not.
        if (try? JSON.parse(data))?["error"].string == "invalid_grant" {
            log("Google Drive: вход больше не действует, нужен новый")
            token = nil
            keep(nil)
            needsSignIn = true
        }
        throw DriveError(status: status, message: "Google не продлил вход (\(Self.reason(data, status)))")
    }

    func disconnect() async {
        guard let t = token else { return }
        token = nil
        keep(nil)
        needsSignIn = false
        var req = Self.form([("token", t.refresh)])
        req.url = URL(string: "https://oauth2.googleapis.com/revoke")
        _ = try? await send(req)
        log("Google Drive: отключён")
    }

    private func set(_ t: GoogleToken) {
        token = t
        needsSignIn = false
        keep(t)
    }

    private func open(_ url: URL, scheme: String) async throws -> URL {
        try await withCheckedThrowingContinuation { c in
            let s = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme) { back, error in
                if let back { c.resume(returning: back) } else {
                    c.resume(throwing: error ?? DriveError(status: 0, message: "Вход не завершён"))
                }
            }
            let a = SignInAnchor()
            s.presentationContextProvider = a
            anchor = a
            session = s
            s.start()
        }
    }

    /// The code in the address Google came back with.
    nonisolated static func code(from url: URL, state: String) throws -> String {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ n: String) -> String? { items.first { $0.name == n }?.value }
        guard value("state") == state else { throw DriveError(status: 0, message: "Ответ Google не от этого входа, попробуйте ещё раз") }
        if let e = value("error") {
            throw DriveError(status: 0, message: e == "access_denied" ? "Доступ к Google Drive не разрешён" : "Google: \(e)")
        }
        guard let code = value("code"), !code.isEmpty else { throw DriveError(status: 0, message: "Google не вернул код входа") }
        return code
    }

    nonisolated private static func reason(_ data: Data, _ status: Int) -> String {
        let j = try? JSON.parse(data)
        return j?["error_description"].string ?? j?["error"].string ?? "ошибка \(status)"
    }

    nonisolated static func form(_ params: [(String, String)]) -> URLRequest {
        var req = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!, timeoutInterval: 20)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var ok = CharacterSet.alphanumerics
        ok.insert(charactersIn: "-._~")
        req.httpBody = Data(params.map { "\($0.0)=\($0.1.addingPercentEncoding(withAllowedCharacters: ok) ?? "")" }
            .joined(separator: "&").utf8)
        return req
    }

    nonisolated private static func random(_ n: Int) -> String {
        var b = [UInt8](repeating: 0, count: n)
        _ = SecRandomCopyBytes(kSecRandomDefault, n, &b)
        return Data(b).base64URL
    }
}

private final class SignInAnchor: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated { PlayerWindow.keyWindow() ?? ASPresentationAnchor() }
    }
}
