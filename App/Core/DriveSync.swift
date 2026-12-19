import CryptoKit
import Foundation
import Observation
import UIKit

/// A file in the app's hidden folder on Google Drive.
struct DriveFile: Equatable, Sendable {
    var id: String
    /// «Progress/<device>.json» or a backup's file name.
    var name: String
    var md5: String
    var modified: String
}

/// What has to move between this device's copy of the folder and Drive.
struct DrivePlan: Equatable {
    var upload: [String] = []
    var download: [DriveFile] = []
    var deleteThere: [DriveFile] = []
    var deleteHere: [String] = []

    static let progress = "Progress/"

    /// `here`: names with their md5. `known`: names that were on both sides
    /// before, so a missing one was deleted, not never seen. `own`: this
    /// device's progress file, the only one it writes.
    static func make(here: [String: String], there: [DriveFile], known: Set<String>, own: String) -> DrivePlan {
        var plan = DrivePlan()
        var remote: [String: DriveFile] = [:]
        // An upload whose answer was lost leaves a twin: the newest stays.
        for f in there.sorted(by: { $0.modified > $1.modified }) {
            if remote[f.name] == nil { remote[f.name] = f } else { plan.deleteThere.append(f) }
        }
        for (name, md5) in here.sorted(by: { $0.key < $1.key }) {
            if name == own {
                if remote[name]?.md5 != md5 { plan.upload.append(name) }
            } else if remote[name] == nil {
                if name.hasPrefix(progress) || known.contains(name) { plan.deleteHere.append(name) } else { plan.upload.append(name) }
            }
        }
        for f in remote.values.sorted(by: { $0.name < $1.name }) where f.name != own {
            if f.name.hasPrefix(progress) {
                if here[f.name] != f.md5 { plan.download.append(f) }
            } else if here[f.name] == nil {
                // Backups never change: here or not is all there is to it.
                if known.contains(f.name) { plan.deleteThere.append(f) } else { plan.download.append(f) }
            }
        }
        return plan
    }
}

/// Requests to the hidden folder. The app may see nothing else on the Drive.
struct DriveAPI: Sendable {
    var key: @Sendable (_ refused: String?) async throws -> String
    var send: GoogleAuth.Send

    static let live = DriveAPI(key: { try await GoogleAuth.shared.access(refused: $0) }, send: GoogleAuth.network)
    private static let files = "https://www.googleapis.com/drive/v3/files"
    private static let uploads = "https://www.googleapis.com/upload/drive/v3/files"
    private static let fields = "id,name,md5Checksum,modifiedTime"

    func list() async throws -> [DriveFile] {
        var all: [DriveFile] = [], next: String?
        repeat {
            var c = URLComponents(string: Self.files)!
            c.queryItems = [URLQueryItem(name: "spaces", value: "appDataFolder"), URLQueryItem(name: "pageSize", value: "1000"),
                            URLQueryItem(name: "fields", value: "nextPageToken,files(\(Self.fields))")]
            if let next { c.queryItems?.append(URLQueryItem(name: "pageToken", value: next)) }
            let j = try JSON.parse(try await call(URLRequest(url: c.url!)))
            all += j["files"].array.compactMap(Self.file)
            next = j["nextPageToken"].string
        } while next != nil
        return all
    }

    func download(_ id: String) async throws -> Data {
        try await call(URLRequest(url: URL(string: "\(Self.files)/\(id)?alt=media")!))
    }

    func delete(_ id: String) async throws {
        var req = URLRequest(url: URL(string: "\(Self.files)/\(id)")!)
        req.httpMethod = "DELETE"
        do { _ = try await call(req) } catch let e as DriveError where e.status == 404 {}
    }

    /// A new file, or new contents for the one with this id.
    func upload(_ name: String, _ data: Data, id: String?) async throws -> DriveFile {
        var req: URLRequest
        if let id {
            req = URLRequest(url: URL(string: "\(Self.uploads)/\(id)?uploadType=media&fields=\(Self.fields)")!)
            req.httpMethod = "PATCH"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = data
        } else {
            req = URLRequest(url: URL(string: "\(Self.uploads)?uploadType=multipart&fields=\(Self.fields)")!)
            req.httpMethod = "POST"
            let edge = "animelib-\(UUID().uuidString)"
            req.setValue("multipart/related; boundary=\(edge)", forHTTPHeaderField: "Content-Type")
            let about = try JSONSerialization.data(withJSONObject: ["name": name, "parents": ["appDataFolder"]])
            var body = Data("--\(edge)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".utf8)
            body += about
            body += Data("\r\n--\(edge)\r\nContent-Type: application/json\r\n\r\n".utf8)
            body += data
            body += Data("\r\n--\(edge)--".utf8)
            req.httpBody = body
        }
        guard let f = Self.file(try JSON.parse(try await call(req))) else {
            throw DriveError(status: 0, message: "Google Drive не подтвердил запись")
        }
        return f
    }

    private static func file(_ j: JSON) -> DriveFile? {
        guard let id = j["id"].string, let name = j["name"].string else { return nil }
        return DriveFile(id: id, name: name, md5: j["md5Checksum"].string ?? "", modified: j["modifiedTime"].string ?? "")
    }

    /// A refused key is renewed and the request sent once more.
    private func call(_ request: URLRequest) async throws -> Data {
        var refused: String?
        while true {
            let k = try await key(refused)
            var req = request
            req.timeoutInterval = 20
            req.setValue("Bearer \(k)", forHTTPHeaderField: "Authorization")
            let (data, status) = try await send(req)
            if (200..<300).contains(status) { return data }
            if status == 401, refused == nil { refused = k; continue }
            let why = (try? JSON.parse(data))?["error"]["message"].string
            throw DriveError(status: status, message: why ?? "Google Drive ответил ошибкой \(status)")
        }
    }
}

/// Keeps this device's copy of the folder and the one on Google Drive the
/// same. The rest of the app works with the copy as with any other shared
/// folder, so it goes on without internet too.
@MainActor
@Observable
final class DriveSync {
    static let shared = DriveSync(root: DriveSync.mirror, api: .live)

    nonisolated static let mirror = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("GoogleDrive", isDirectory: true).appendingPathComponent(SharedFolder.name, isDirectory: true)

    /// The last time both sides were the same.
    private(set) var lastSync: Date?
    private(set) var problem: String?

    @ObservationIgnored private let root: URL
    @ObservationIgnored private let api: DriveAPI
    @ObservationIgnored private var running: Task<Bool, Never>?
    @ObservationIgnored private var ownId: String?
    @ObservationIgnored private var sentAt = Date.distantPast

    init(root: URL, api: DriveAPI) {
        self.root = root
        self.api = api
    }

    nonisolated static func ownName(_ device: String) -> String { DrivePlan.progress + device + ".json" }

    /// Brings both sides together. True when something came to this device.
    /// Called while it runs, it waits and runs again: something may have
    /// been written meanwhile.
    @discardableResult
    func sync(device: String) async -> Bool {
        let before = running
        let task = Task { () -> Bool in
            _ = await before?.value
            return await exchange(Self.ownName(device))
        }
        running = task
        return await task.value
    }

    private func exchange(_ own: String) async -> Bool {
        let bg = UIApplication.shared.beginBackgroundTask(withName: "google-drive")
        defer { UIApplication.shared.endBackgroundTask(bg) }
        do {
            let root = self.root
            let there = try await api.list()
            let (here, known) = await Task.detached { (Self.local(root), Self.known(root)) }.value
            let plan = DrivePlan.make(here: here, there: there, known: known, own: own)
            var ids: [String: String] = [:]
            for f in there where !plan.deleteThere.contains(f) { ids[f.name] = f.id }
            var both = Set(there.map(\.name)).intersection(here.keys)
            ownId = ids[own]
            // Other devices' news first: it is what the user is waiting for.
            for f in plan.download {
                let data = try await api.download(f.id)
                try await Task.detached { try Self.write(data, to: root.appendingPathComponent(f.name)) }.value
                both.insert(f.name)
            }
            for name in plan.upload {
                // Deleted or cleared away meanwhile: nothing to send.
                guard let data = try? Data(contentsOf: root.appendingPathComponent(name)) else { continue }
                let f = try await api.upload(name, data, id: ids[name])
                if name == own { ownId = f.id; sentAt = Date() }
                both.insert(name)
            }
            for f in plan.deleteThere { try await api.delete(f.id) }
            for name in plan.deleteHere { try? FileManager.default.removeItem(at: root.appendingPathComponent(name)) }
            both.subtract(plan.deleteHere)
            let keep = both
            await Task.detached { Self.setKnown(keep, root) }.value
            lastSync = Date()
            if problem != nil { log("Google Drive: связь есть") }
            problem = nil
            if !plan.download.isEmpty || !plan.upload.isEmpty || !plan.deleteThere.isEmpty || !plan.deleteHere.isEmpty {
                log("Google Drive: получено \(plan.download.count), отправлено \(plan.upload.count), удалено \(plan.deleteThere.count + plan.deleteHere.count)")
            }
            return !plan.download.isEmpty || !plan.deleteHere.isEmpty
        } catch {
            fail(error)
            return false
        }
    }

    /// Sends this device's file alone, right after it was written. While an
    /// episode plays, not more than once a minute; a pause, closing the
    /// player or leaving the app (`now`) sends at once.
    /// True when it was sent.
    func sendOwn(device: String, now: Bool) async -> Bool {
        guard now || Date().timeIntervalSince(sentAt) > 60 else { return false }
        guard let ownId else {
            await sync(device: device)
            return problem == nil
        }
        let name = Self.ownName(device)
        let before = running
        let task = Task { () -> Bool in
            _ = await before?.value
            let bg = UIApplication.shared.beginBackgroundTask(withName: "google-drive")
            defer { UIApplication.shared.endBackgroundTask(bg) }
            guard let data = try? Data(contentsOf: root.appendingPathComponent(name)) else { return false }
            do {
                _ = try await api.upload(name, data, id: ownId)
                sentAt = Date()
                lastSync = sentAt
                problem = nil
            } catch let e as DriveError where e.status == 404 {
                // The folder was cleared on Google's side: made anew.
                self.ownId = nil
                return await exchange(name)
            } catch {
                fail(error)
            }
            return false
        }
        running = task
        _ = await task.value
        return problem == nil
    }

    /// Another account, or none: what it held is no longer known.
    func forget() {
        ownId = nil
        sentAt = .distantPast
        lastSync = nil
        problem = nil
        try? FileManager.default.removeItem(at: Self.knownFile(root))
    }

    private func fail(_ error: Error) {
        let text = error.localizedDescription
        if problem != text { log("Google Drive: \(text)") }
        problem = text
    }

    // MARK: This device's copy

    nonisolated static func md5(_ d: Data) -> String {
        Insecure.MD5.hash(data: d).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated private static func knownFile(_ root: URL) -> URL { root.appendingPathComponent(".known") }

    nonisolated private static func known(_ root: URL) -> Set<String> {
        guard let d = try? Data(contentsOf: knownFile(root)) else { return [] }
        return (try? JSONDecoder().decode(Set<String>.self, from: d)) ?? []
    }

    nonisolated private static func setKnown(_ names: Set<String>, _ root: URL) {
        if let d = try? JSONEncoder().encode(names) { try? write(d, to: knownFile(root)) }
    }

    nonisolated private static func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    nonisolated private static func local(_ root: URL) -> [String: String] {
        var out: [String: String] = [:]
        for (dir, prefix) in [(root, ""), (root.appendingPathComponent(ProgressSync.folder), DrivePlan.progress)] {
            for f in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where f.hasSuffix(".json") && !f.hasPrefix(".") {
                guard let d = try? Data(contentsOf: dir.appendingPathComponent(f)) else { continue }
                out[prefix + f] = md5(d)
            }
        }
        return out
    }
}
