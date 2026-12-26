import XCTest
@testable import AnimeLib

/// Marks of every source in one list: what is skipped by itself and what
/// is only offered, on One Piece 772 in the Shachiburi dub.
final class SkipCombineTests: XCTestCase {
    private let keys = [Prefs.Key.skipOpening, Prefs.Key.skipEnding, Prefs.Key.skipRecap]
    private var saved: [String: Any] = [:]

    override func setUp() {
        for k in keys { saved[k] = UserDefaults.standard.object(forKey: k) }
    }

    override func tearDown() {
        for k in keys { UserDefaults.standard.set(saved[k], forKey: k) }
    }

    private func seg(_ kind: SkipSegment.Kind, _ from: Double, _ to: Double, hint: Bool = false) -> SkipSegment {
        SkipSegment(kind: kind, from: from, to: to, hint: hint ? true : nil)
    }

    /// The sound of this dub found 0:00–3:56 shared with 771 and 773;
    /// AniSkip says the recap starts at 2:47; Kodik's subtitles marked
    /// only 0:00–1:02. The opening ends where the recap starts.
    func testSoundSplitByRecap() {
        let list = PlayerModel.combine([
            seg(.opening, 0, 236),
            seg(.opening, 0, 62, hint: true),
            seg(.recap, 167, 342, hint: true),
        ])
        XCTAssertEqual(list, [seg(.opening, 0, 167), seg(.recap, 167, 342)])
    }

    /// Every mark on the line is skipped by itself when its switch is on,
    /// a base's too (2.59.2: «есть галочка — пропускаем автоматически»).
    func testSwitchSkipsEveryMark() {
        UserDefaults.standard.set(true, forKey: Prefs.Key.skipOpening)
        UserDefaults.standard.set(true, forKey: Prefs.Key.skipRecap)
        UserDefaults.standard.set(true, forKey: Prefs.Key.skipEnding)
        let list = PlayerModel.combine([seg(.opening, 0, 62, hint: true), seg(.recap, 167, 342, hint: true),
                                        seg(.ending, 1394, 1440, hint: true)])
        XCTAssertEqual(list.count, 3)
        XCTAssertTrue(list.allSatisfy { PlayerModel.byItself($0) }, "the switch is on: skipped")
        XCTAssertTrue(PlayerModel.byItself(seg(.opening, 0, 162)), "this dub's own opening is")
        UserDefaults.standard.set(false, forKey: Prefs.Key.skipEnding)
        XCTAssertFalse(PlayerModel.byItself(seg(.ending, 1394, 1440, hint: true)), "the switch is off: not")
        UserDefaults.standard.set(true, forKey: Prefs.Key.skipEnding)
    }

    /// The recap has its own switch.
    func testRecapSwitch() {
        UserDefaults.standard.set(true, forKey: Prefs.Key.skipOpening)
        UserDefaults.standard.set(false, forKey: Prefs.Key.skipRecap)
        XCTAssertFalse(PlayerModel.byItself(seg(.recap, 167, 342)))
        UserDefaults.standard.set(true, forKey: Prefs.Key.skipRecap)
        XCTAssertTrue(PlayerModel.byItself(seg(.recap, 167, 342)))
    }

    /// The site's title card after the recap and an opening found
    /// elsewhere at 0:00 don't overlap: both stay.
    func testMarksThatDontOverlapStay() {
        let list = PlayerModel.combine([seg(.opening, 329, 343), seg(.opening, 0, 162)])
        XCTAssertEqual(list, [seg(.opening, 0, 162), seg(.opening, 329, 343)])
    }

    /// A recap right after the opening is not glued to it.
    func testRecapIsNotMergedIntoOpening() {
        XCTAssertEqual(SkipDetector.merge([seg(.opening, 0, 162), seg(.recap, 163, 342)]),
                       [seg(.opening, 0, 162), seg(.recap, 163, 342)])
    }
}

/// Marks of other releases that disagree: AniSkip's recap starts at 2:47,
/// Kodik's subtitles mark an opening up to 1:02, Anime-Skip one up to
/// 2:45. The one that ends where the recap starts is taken.
final class SkipPickTests: XCTestCase {
    private func hint(_ kind: SkipSegment.Kind, _ from: Double, _ to: Double) -> SkipSegment {
        SkipSegment(kind: kind, from: from, to: to, hint: true)
    }

    func testOpeningThatMeetsTheRecapWins() {
        let list = OpenSkips.pick([
            [hint(.recap, 167, 342), hint(.ending, 1399, 1435)],
            [hint(.opening, 0, 62)],
            [],
            [hint(.opening, 15, 165), hint(.recap, 165, 330)],
        ])
        XCTAssertEqual(list, [hint(.opening, 15, 165), hint(.recap, 167, 342), hint(.ending, 1399, 1435)])
    }

    /// One Piece 780: Anime-Skip ran the recap from 2:45 to the credits at
    /// 23:20, AniSkip starts the opening at 2:49. No recap over the episode.
    func testRecapEndsWhereTheNextPartStarts() {
        let list = OpenSkips.pick([
            [hint(.opening, 169, 259)],
            [hint(.ending, 1200, 1260)],
            [],
            [hint(.opening, 15, 165), hint(.recap, 165, 1400)],
        ])
        XCTAssertFalse(list.contains { $0.kind == .recap && $0.to - $0.from > 8 * 60 }, "no recap over the whole episode")
        XCTAssertTrue(list.contains(hint(.opening, 169, 259)))
    }

    /// Alone, a recap longer than any recap is dropped.
    func testBrokenRecapIsDropped() {
        XCTAssertEqual(OpenSkips.pick([[hint(.recap, 165, 1400)]]), [])
        XCTAssertEqual(PlayerModel.combine([hint(.recap, 165, 1400), hint(.opening, 0, 90)]), [hint(.opening, 0, 90)])
    }

    func testWithoutRecapTheFirstSourceStays() {
        let list = OpenSkips.pick([[], [hint(.opening, 0, 62)], [], [hint(.opening, 15, 165)]])
        XCTAssertEqual(list, [hint(.opening, 0, 62)])
    }

    /// One Piece 782: Kodik's ending (20:00–21:00) gives way to the one heard
    /// in the episode itself; the bases still fill what the sound missed.
    func testSoundWinsItsPart() {
        let sound = [SkipSegment(kind: .ending, from: 1300, to: 1390, source: "звук"),
                     SkipSegment(kind: .intro, from: 0, to: 6, source: "звук")]
        let bases = [SkipSegment(kind: .ending, from: 1200, to: 1260, source: "Kodik · Shachiburi"),
                     SkipSegment(kind: .opening, from: 10, to: 100, hint: true, source: "AniSkip"),
                     SkipSegment(kind: .recap, from: 100, to: 160, hint: true, source: "AniSkip")]
        let out = PlayerModel.soundFirst(sound, bases)
        XCTAssertFalse(out.contains { $0.source == "Kodik · Shachiburi" }, "the heard ending wins")
        XCTAssertTrue(out.contains { $0.kind == .opening }, "the opening the sound missed comes from the bases")
        XCTAssertTrue(out.contains { $0.kind == .recap }, "and the recap too")
        XCTAssertEqual(PlayerModel.soundFirst([], bases).count, 3, "nothing heard: the bases stay")
    }

    /// The list of skips names where each mark is from.
    @MainActor
    func testListNamesTheSource() {
        func n(_ src: String) -> String { SkipInfo.shortSource(SkipSegment(kind: .opening, from: 0, to: 90).from(src)) }
        XCTAssertEqual(n("сайт"), "AnimeLib")
        XCTAssertEqual(n("сайт · AniDub"), "AnimeLib")
        XCTAssertEqual(n("Kodik · Shachiburi"), "Kodik")
        XCTAssertEqual(n("AniSkip"), "AniSkip")
        XCTAssertEqual(n("звук · Anime-Skip"), "Anime-Skip")
        XCTAssertEqual(n("звук и AniSkip"), "AniSkip")
        XCTAssertEqual(n("AniLibria"), "AniLibria")
        XCTAssertEqual(n("звук"), "Алгоритм")
        XCTAssertEqual(SkipInfo.line(SkipSegment(kind: .opening, from: 0, to: 90).from("сайт")).components(separatedBy: " · ").last,
                       "AnimeLib", "the card under the video says the same")
    }

    @MainActor
    func testMarkSaysWhoseDub() throws {
        let dub = try XCTUnwrap(Translation(JSON.parse(Data(
            #"{"id":5,"player":"Kodik","src":"//k/5","views":1,"team":{"id":5,"name":"Shachiburi"},"translation_type":{"id":2}}"#.utf8))))
        func o(_ src: String) -> String {
            let r = SkipInfo.origin(SkipSegment(kind: .opening, from: 0, to: 90).from(src), dub: dub)
            return "\(r.whose) | \(r.from)"
        }
        XCTAssertEqual(o("звук и Anime-Skip"), "Ваша озвучка | звук и Anime-Skip")
        XCTAssertEqual(o("Kodik · Shachiburi"), "Ваша озвучка | Kodik")
        XCTAssertEqual(o("сайт"), "Ваша озвучка | сайт")
        XCTAssertEqual(o("сайт · AniDub"), "Другая озвучка: AniDub | сайт")
        XCTAssertEqual(o("Kodik · субтитры Crunchyroll"), "Другая озвучка: субтитры Crunchyroll | Kodik")
        XCTAssertEqual(o("AniSkip"), "Без привязки к озвучке | AniSkip")
        XCTAssertEqual(o("AniLibria"), "Ваша озвучка | AniLibria")
    }
}
