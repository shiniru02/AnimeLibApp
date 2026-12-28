import AVFoundation
import XCTest
@testable import AnimeLib

/// Kodik's links go out of date: the player asks for a new one and goes on
/// from the same spot, after a return to the app or a failure.
@MainActor
final class KodikReturnTests: XCTestCase {
    private var video: URL!
    private let dead = URL(fileURLWithPath: "/nowhere/old.mp4")
    /// Every question to Kodik: was a new link asked for.
    private var asked: [Bool] = []
    private var keep: ((URL, Bool) async -> [Int: URL]?)!

    override func setUp() async throws {
        video = try await TestVideo.make(seconds: 30)
        keep = PlayerModel.kodikLinks
    }

    override func tearDown() async throws {
        PlayerModel.kodikLinks = keep
        try? FileManager.default.removeItem(at: video)
    }

    private func answer(_ body: @escaping (_ fresh: Bool) -> [Int: URL]?) {
        PlayerModel.kodikLinks = { [weak self, keep] page, fresh in
            // The app around the test may be getting an episode ready itself.
            guard page.host == "kodik.invalid" else { return await keep!(page, fresh) }
            self?.asked.append(fresh)
            return body(fresh)
        }
    }

    /// Not shown on screen, so nothing is recorded or sent anywhere.
    private func model() throws -> (PlayerModel, Translation) {
        let t = try XCTUnwrap(Translation(try JSON.parse(Data(
            #"{"id":1,"player":"Kodik","src":"//kodik.invalid/x","team":{"id":7,"name":"Тест"}}"#.utf8))))
        let e = try XCTUnwrap(Episode(try JSON.parse(Data(#"{"id":1,"number":"1","item_number":1}"#.utf8)), index: 0))
        let m = PlayerModel(anime: Anime(slug: "test", title: "Тест", cover: nil), episodes: [e], episode: e)
        m.autoplay = false
        m.translations = [t]
        return (m, t)
    }

    private func wait(_ what: String, _ ok: () -> Bool) async {
        for _ in 0..<500 {
            if ok() { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("never happened: \(what)")
    }

    func testDeadLinkIsRenewedAtTheSameSpot() async throws {
        let (m, t) = try model()
        let good = video!
        answer { [dead] fresh in [720: fresh ? good : dead] }
        await m.play(t, at: 12)
        await wait("the new link plays") { m.settledAt != nil }
        XCTAssertEqual(asked, [false, true])
        XCTAssertEqual(m.mode, .native)
        XCTAssertEqual(m.currentTime, 12, accuracy: 3.5)
        XCTAssertEqual(m.player.rate, 0)
        m.player.replaceCurrentItem(with: nil)
    }

    /// Kodik plays only in the app's player, so the skips are always its own:
    /// a page that gives no video is asked again, never shown as Kodik's player.
    func testNoVideoIsAskedAgainAndPlaysHere() async throws {
        let (m, t) = try model()
        let good = video!
        var answers = 0
        answer { _ in answers += 1; return answers < 3 ? nil : [720: good] }
        await m.play(t, at: nil)
        XCTAssertEqual(asked, [false, true, true])
        await wait("the video plays in the app's player") { m.settledAt != nil }
        XCTAssertEqual(m.mode, .native)
        XCTAssertNotEqual(m.skipStatus, .none, "the app looks for the skips itself")
        m.player.replaceCurrentItem(with: nil)
    }

    /// No video at all: said so with «Повторить», which asks Kodik anew from the same spot.
    func testNoVideoAtAllSaysSoWithRetry() async throws {
        let keepPauses = PlayerModel.kodikRetryPauses
        PlayerModel.kodikRetryPauses = [0, 0]
        defer { PlayerModel.kodikRetryPauses = keepPauses }
        let (m, t) = try model()
        let good = video!
        var works = false
        answer { _ in works ? [720: good] : nil }
        await m.play(t, at: 15)
        XCTAssertEqual(asked, [false, true, true])
        XCTAssertEqual(m.mode, .message("Kodik не отдал видео этой серии."))
        XCTAssertEqual(m.kodikRetrySpot, .some(15))
        works = true
        await m.retryKodik()
        await wait("«Повторить» plays it here") { m.settledAt != nil }
        XCTAssertEqual(m.mode, .native)
        XCTAssertNil(m.kodikRetrySpot)
        XCTAssertEqual(m.currentTime, 15, accuracy: 3.5)
        m.player.replaceCurrentItem(with: nil)
    }

    func testVideoLostWhileAwayGoesOnAfterReturn() async throws {
        let (m, t) = try model()
        let good = video!
        answer { _ in [480: good, 720: good] }
        await m.play(t, at: 20, quality: 480)
        await wait("the video is ready") { m.settledAt != nil }
        m.position = 20
        m.player.replaceCurrentItem(with: nil)
        m.returnedToApp()
        await wait("a new link was asked for") { self.asked == [false, true] }
        await wait("the video is ready again") { m.settledAt != nil && m.player.currentItem != nil }
        XCTAssertEqual(m.quality, 480, "the quality stays")
        XCTAssertEqual(m.currentTime, 20, accuracy: 3.5)
        m.player.replaceCurrentItem(with: nil)
    }

    func testOpeningCutOffIsTakenUpOnReturn() async throws {
        let (m, t) = try model()
        let good = video!
        answer { _ in [720: good] }
        m.current = t
        m.cutOff = true
        m.cutOffSpot = 15
        m.returnedToApp()
        await wait("the video is ready") { m.settledAt != nil }
        XCTAssertFalse(m.cutOff)
        XCTAssertEqual(m.currentTime, 15, accuracy: 3.5)
        m.player.replaceCurrentItem(with: nil)
    }

    /// Kodik giving only dead links is asked twice, not forever.
    func testDeadLinksAreNotAskedForever() async throws {
        let (m, t) = try model()
        answer { [dead] _ in [720: dead] }
        await m.play(t, at: nil)
        await wait("asked twice") { self.asked.filter { $0 }.count == 2 }
        await wait("the usual retries instead") { m.networkRetries == 1 }
        XCTAssertEqual(asked.filter { $0 }.count, 2)
        m.loadToken = UUID()
    }
}

/// A short video made on the spot: grey frames, no sound.
enum TestVideo {
    static func make(seconds: Int) async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("test-\(UUID().uuidString).mp4")
        let w = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 64,
        ])
        w.add(input)
        guard w.startWriting() else { throw w.error ?? CocoaError(.fileWriteUnknown) }
        w.startSession(atSourceTime: .zero)
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &buffer)
        for i in 0...(seconds * 2) {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 2_000_000) }
            adaptor.append(buffer!, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 2))
        }
        input.markAsFinished()
        await w.finishWriting()
        return url
    }
}
