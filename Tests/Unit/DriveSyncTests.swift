import XCTest
@testable import AnimeLib

/// Google Drive: what moves where, renewing the sign-in, and two devices
/// meeting over a pretend Drive.
@MainActor
final class DriveSyncTests: XCTestCase {
    private func file(_ name: String, _ md5: String, id: String? = nil, at: String = "1") -> DriveFile {
        DriveFile(id: id ?? name, name: name, md5: md5, modified: at)
    }

    // MARK: The plan

    func testOwnSpotsGoUpAndOthersComeDown() {
        let p = DrivePlan.make(here: ["Progress/A.json": "new", "Progress/B.json": "old"],
                               there: [file("Progress/A.json", "old"), file("Progress/B.json", "new"), file("Progress/C.json", "x")],
                               known: [], own: "Progress/A.json")
        XCTAssertEqual(p.upload, ["Progress/A.json"])
        XCTAssertEqual(p.download.map(\.name), ["Progress/B.json", "Progress/C.json"])
        XCTAssertTrue(p.deleteThere.isEmpty && p.deleteHere.isEmpty)
    }

    func testNothingMovesWhenBothSidesAreTheSame() {
        let here = ["Progress/A.json": "1", "Progress/B.json": "2", "copy.json": "3"]
        let p = DrivePlan.make(here: here, there: here.map { file($0.key, $0.value) }, known: Set(here.keys), own: "Progress/A.json")
        XCTAssertEqual(p, DrivePlan())
    }

    func testDeletedBackupIsDeletedOnTheOtherSideAndANewOneIsNot() {
        let p = DrivePlan.make(here: ["mine.json": "1", "goneThere.json": "2"],
                               there: [file("goneHere.json", "3"), file("theirs.json", "4")],
                               known: ["goneThere.json", "goneHere.json"], own: "Progress/A.json")
        XCTAssertEqual(p.upload, ["mine.json"])
        XCTAssertEqual(p.download.map(\.name), ["theirs.json"])
        XCTAssertEqual(p.deleteThere.map(\.name), ["goneHere.json"])
        XCTAssertEqual(p.deleteHere, ["goneThere.json"])
    }

    /// The app was installed anew: an empty folder must not empty the Drive.
    func testEmptyDeviceDeletesNothing() {
        let p = DrivePlan.make(here: [:], there: [file("copy.json", "1"), file("Progress/A.json", "2")], known: [], own: "Progress/A.json")
        XCTAssertEqual(p.download.map(\.name), ["copy.json"])
        XCTAssertTrue(p.deleteThere.isEmpty)
    }

    func testOlderTwinIsDeleted() {
        let p = DrivePlan.make(here: ["Progress/A.json": "1"],
                               there: [file("Progress/A.json", "0", id: "old", at: "1"), file("Progress/A.json", "1", id: "new", at: "2")],
                               known: [], own: "Progress/A.json")
        XCTAssertEqual(p.deleteThere.map(\.id), ["old"])
        XCTAssertTrue(p.upload.isEmpty)
    }

    // MARK: The sign-in

    func testClientID() {
        XCTAssertNotNil(GoogleClient.id, "the app is built without its client ID")
        XCTAssertNil(GoogleClient.valid("hello"))
        XCTAssertNil(GoogleClient.valid(".apps.googleusercontent.com"))
        XCTAssertEqual(GoogleClient.valid(" 12-ab.apps.googleusercontent.com\n"), "12-ab.apps.googleusercontent.com")
        XCTAssertEqual(GoogleClient.redirect("12-ab.apps.googleusercontent.com"), "com.googleusercontent.apps.12-ab:/oauth2redirect")
    }

    func testAnswerOfAnotherSignInIsRefused() throws {
        let url = URL(string: "com.googleusercontent.apps.1:/oauth2redirect?code=c&state=s")!
        XCTAssertEqual(try GoogleAuth.code(from: url, state: "s"), "c")
        XCTAssertThrowsError(try GoogleAuth.code(from: url, state: "other"))
        XCTAssertThrowsError(try GoogleAuth.code(from: URL(string: "x:/y?error=access_denied&state=s")!, state: "s"))
    }

    private func auth(expired: Bool, _ status: Int, _ body: String, calls: Counter = Counter(), kept: Box = Box()) -> GoogleAuth {
        GoogleAuth(token: GoogleToken(access: "a1", refresh: "r1", expires: Date().addingTimeInterval(expired ? -5 : 3000)),
                   client: { "1.apps.googleusercontent.com" },
                   send: { req in
                       calls.add()
                       XCTAssertTrue(String(decoding: req.httpBody ?? Data(), as: UTF8.self).contains("refresh_token=r1"))
                       try await Task.sleep(nanoseconds: 20_000_000)
                       return (Data(body.utf8), status)
                   }, keep: { kept.token = $0; kept.times += 1 })
    }

    func testFreshKeyIsNotRenewed() async throws {
        let calls = Counter()
        let key = try await auth(expired: false, 500, "", calls: calls).access()
        XCTAssertEqual(key, "a1")
        XCTAssertEqual(calls.count, 0)
    }

    /// Three requests at once renew it once; the refresh token stays.
    func testExpiredKeyIsRenewedOnce() async throws {
        let calls = Counter(), kept = Box()
        let g = auth(expired: true, 200, #"{"access_token":"a2","expires_in":3600}"#, calls: calls, kept: kept)
        async let x = g.access(), y = g.access(), z = g.access()
        let all = try await [x, y, z]
        XCTAssertEqual(all, ["a2", "a2", "a2"])
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(kept.token?.refresh, "r1")
    }

    func testRefusedKeyIsRenewedBeforeItsTime() async throws {
        let key = try await auth(expired: false, 200, #"{"access_token":"a2","expires_in":3600}"#).access(refused: "a1")
        XCTAssertEqual(key, "a2")
    }

    func testTakenBackSignInAsksForANewOne() async {
        let kept = Box()
        let g = auth(expired: true, 400, #"{"error":"invalid_grant"}"#, kept: kept)
        do { _ = try await g.access(); XCTFail("no key") } catch {}
        XCTAssertFalse(g.isConnected)
        XCTAssertTrue(g.needsSignIn)
        XCTAssertEqual(kept.times, 1)
        XCTAssertNil(kept.token)
    }

    func testServerFaultKeepsTheSignIn() async {
        let g = auth(expired: true, 503, "busy")
        do { _ = try await g.access(); XCTFail("no key") } catch {}
        XCTAssertTrue(g.isConnected)
        XCTAssertFalse(g.needsSignIn)
    }

    // MARK: Two devices

    func testTwoDevicesMeet() async throws {
        let drive = PretendDrive()
        let a = try device("A"), b = try device("B")
        defer { for d in [a, b] { try? FileManager.default.removeItem(at: d) } }
        let syncA = DriveSync(root: a, api: drive.api), syncB = DriveSync(root: b, api: drive.api)
        try write("Progress/A.json", "spot 1", a)
        try write("copy.json", "backup", a)
        await syncA.sync(device: "A")
        let came = await syncB.sync(device: "B")
        XCTAssertTrue(came)
        XCTAssertEqual(read("Progress/A.json", b), "spot 1")
        XCTAssertEqual(read("copy.json", b), "backup")

        // Watched on: only the spot goes up, into the same file.
        try write("Progress/A.json", "spot 2", a)
        let sent = await syncA.sendOwn(device: "A", now: true)
        XCTAssertTrue(sent)
        XCTAssertEqual(drive.names, ["Progress/A.json", "copy.json"])
        await syncB.sync(device: "B")
        XCTAssertEqual(read("Progress/A.json", b), "spot 2")

        // While it plays, not again right away.
        let again = await syncA.sendOwn(device: "A", now: false)
        XCTAssertFalse(again)

        // A copy deleted on one is gone on both, and doesn't come back.
        try FileManager.default.removeItem(at: b.appendingPathComponent("copy.json"))
        await syncB.sync(device: "B")
        await syncA.sync(device: "A")
        XCTAssertNil(read("copy.json", a))
        XCTAssertEqual(drive.names, ["Progress/A.json"])
        XCTAssertNil(syncA.problem)
    }

    /// Marks set on the iPad reach the iPhone through Google Drive.
    func testMarksGoOverTheDrive() async throws {
        let drive = PretendDrive()
        let pad = try device("A"), phone = try device("B")
        defer { for d in [pad, phone] { try? FileManager.default.removeItem(at: d) } }
        let id = 990_000_000 + Int.random(in: 0..<900_000)
        func put(_ m: EpisodeMarks) async throws {
            try ProgressFile.encode(ProgressFile(device: "A", titles: [], marks: m))
                .write(to: pad.appendingPathComponent("Progress/A.json"))
            await DriveSync(root: pad, api: drive.api).sync(device: "A")
            await DriveSync(root: phone, api: drive.api).sync(device: "B")
            let came = try ProgressFile.decode(Data(contentsOf: phone.appendingPathComponent("Progress/A.json")))
            Store.shared.takeMarks(from: [came])
        }
        try await put(EpisodeMarks(watched: [id: 1000]))
        XCTAssertEqual(Store.shared.progress[id]?.watched, true)
        try await put(EpisodeMarks(unwatched: [id: 2000]))
        XCTAssertEqual(Store.shared.progress[id]?.watched, false)
        XCTAssertEqual(Store.shared.progress[id]?.unmarked, true)
    }

    func testWithoutInternetNothingIsLost() async throws {
        let drive = PretendDrive()
        let a = try device("A")
        defer { try? FileManager.default.removeItem(at: a) }
        try write("copy.json", "backup", a)
        let sync = DriveSync(root: a, api: drive.api)
        drive.offline = true
        await sync.sync(device: "A")
        XCTAssertNotNil(sync.problem)
        XCTAssertEqual(read("copy.json", a), "backup")
        drive.offline = false
        await sync.sync(device: "A")
        XCTAssertNil(sync.problem)
        XCTAssertEqual(drive.names, ["copy.json"])
    }

    private func device(_ name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("drive-\(name)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url.appendingPathComponent("Progress"), withIntermediateDirectories: true)
        return url
    }

    private func write(_ name: String, _ text: String, _ root: URL) throws {
        try Data(text.utf8).write(to: root.appendingPathComponent(name))
    }

    private func read(_ name: String, _ root: URL) -> String? {
        (try? Data(contentsOf: root.appendingPathComponent(name))).map { String(decoding: $0, as: UTF8.self) }
    }
}

final class Box: @unchecked Sendable { var token: GoogleToken?; var times = 0 }

/// Answers like Google Drive, from memory. The first request with each key
/// is refused once, as with a key that ran out on the way.
final class PretendDrive: @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String: (name: String, data: Data, at: Int)] = [:]
    private var clock = 0
    private var refusedOnce = false
    var offline = false
    var names: [String] { lock.withLock { files.values.map(\.name).sorted() } }

    var api: DriveAPI { DriveAPI(key: { $0 == nil ? "k1" : "k2" }, send: { try self.answer($0) }) }

    private func answer(_ req: URLRequest) throws -> (Data, Int) {
        try lock.withLock {
            if offline { throw URLError(.notConnectedToInternet) }
            XCTAssertEqual(req.url?.host, "www.googleapis.com")
            if !refusedOnce { refusedOnce = true; return (Data(), 401) }
            clock += 1
            let url = req.url!, id = url.lastPathComponent
            switch req.httpMethod ?? "GET" {
            case "GET" where id == "files":
                XCTAssertTrue(url.query?.contains("spaces=appDataFolder") == true)
                return (try JSONSerialization.data(withJSONObject: ["files": files.map { about($0.key) }]), 200)
            case "GET": return files[id].map { ($0.data, 200) } ?? (Data(), 404)
            case "DELETE": return (Data(), files.removeValue(forKey: id) == nil ? 404 : 204)
            case "PATCH":
                guard files[id] != nil else { return (Data(), 404) }
                files[id]!.data = req.httpBody!
                files[id]!.at = clock
                return (try JSONSerialization.data(withJSONObject: about(id)), 200)
            default:
                let parts = String(decoding: req.httpBody!, as: UTF8.self).components(separatedBy: "\r\n\r\n")
                let json = try JSON.parse(Data(parts[1].components(separatedBy: "\r\n--")[0].utf8))
                XCTAssertEqual(json["parents"].array.first?.string, "appDataFolder")
                let new = "id\(clock)"
                files[new] = (json["name"].string!, Data(parts[2].components(separatedBy: "\r\n--")[0].utf8), clock)
                return (try JSONSerialization.data(withJSONObject: about(new)), 200)
            }
        }
    }

    private func about(_ id: String) -> [String: Any] {
        let f = files[id]!
        return ["id": id, "name": f.name, "md5Checksum": DriveSync.md5(f.data), "modifiedTime": String(format: "%05d", f.at)]
    }
}
