import XCTest
@testable import AnimeLib

/// The marks set by hand («Исправить»): they stand over what was found, for
/// that episode and dub only, and travel to the other devices.
@MainActor
final class SkipFixesTests: XCTestCase {
    private var file: URL!

    override func setUp() {
        file = FileManager.default.temporaryDirectory.appendingPathComponent("fixes-\(UUID().uuidString).json")
    }

    override func tearDown() { try? FileManager.default.removeItem(at: file) }

    private func fix(_ kind: SkipSegment.Kind, _ from: Double?, _ to: Double?, episode: Int = 7, team: String = "5-2",
                     at: Date = Date()) -> SkipFixes.Fix {
        .init(date: at, build: "t", title: "T", slug: "t", episode: "1", episodeId: episode, dub: "D", team: team,
              kind: kind, from: from, to: to, found: [], log: [])
    }

    private let found = [SkipSegment(kind: .intro, from: 0, to: 6, source: "звук"),
                         SkipSegment(kind: .opening, from: 147, to: 236, source: "звук"),
                         SkipSegment(kind: .ending, from: 1300, to: 1390, source: "Kodik · D")]

    func testTheUsersPartStandsOverTheFoundOne() {
        let f = SkipFixes(file: file)
        f.set(fix(.opening, 60, 150))
        let out = f.applied(found, episode: 7, team: "5-2")
        XCTAssertEqual(out.filter { $0.kind == .opening }.map(\.from), [60])
        XCTAssertEqual(out.first { $0.kind == .opening }?.source, SkipFixes.source)
        XCTAssertEqual(out.count, 3, "the rest stays: \(out)")
        // Another dub or episode isn't touched.
        XCTAssertEqual(f.applied(found, episode: 7, team: "k5-2"), found)
        XCTAssertEqual(f.applied(found, episode: 8, team: "5-2"), found)
    }

    /// «Удалить метку»: there is no such part in this episode.
    func testARemovedPartIsLeftOut() {
        let f = SkipFixes(file: file)
        f.set(fix(.ending, nil, nil))
        XCTAssertFalse(f.applied(found, episode: 7, team: "5-2").contains { $0.kind == .ending })
    }

    /// A part found where the user put another kind is the same stretch.
    func testAFoundPartUnderTheUsersOneGoes() {
        let f = SkipFixes(file: file)
        f.set(fix(.recap, 140, 240))
        let out = f.applied(found, episode: 7, team: "5-2")
        XCTAssertFalse(out.contains { $0.kind == .opening }, "\(out)")
        XCTAssertTrue(out.contains { $0.kind == .recap })
    }

    func testKeptAndTakenFromAnotherDevice() {
        let f = SkipFixes(file: file)
        f.set(fix(.opening, 60, 150, at: Date(timeIntervalSince1970: 100)))
        XCTAssertEqual(SkipFixes(file: file).count, 1, "kept after a restart")
        // The other device's later fix of the part wins, an older one doesn't.
        let items = f.items()
        XCTAssertEqual(items.count, 1)
        let key = String(items.keys.first!.dropFirst(4))
        var later = fix(.opening, 61, 151, at: Date(timeIntervalSince1970: 200))
        f.take([key: later])
        XCTAssertEqual(f.fixes(episode: 7, team: "5-2").first?.from, 61)
        later.from = 10
        later.date = Date(timeIntervalSince1970: 150)
        f.take([key: later])
        XCTAssertEqual(f.fixes(episode: 7, team: "5-2").first?.from, 61)
        XCTAssertEqual(SkipFixes.decode(items.values.first)?.from, 60, "travels as JSON")
    }
}
