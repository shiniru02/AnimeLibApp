import XCTest
@testable import AnimeLib

/// Signs in the site's subtitle files come in pairs: the line itself and an
/// outline copy under it with a see-through fill. Each shows once.
final class SubtitleSignsTests: XCTestCase {
    // From «Ао Аси 2», episode 11, AniLiberty, at 21:39.
    private let ass = """
    [Events]
    Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
    Dialogue: 1,0:21:32.81,0:21:39.81,Основной,Надпись,0,0,0,sign,{\\fnExcalifont\\b1\\shad0\\bord0\\pos(783,318)}Никайдо
    Dialogue: 0,0:21:32.81,0:21:39.81,Основной,Надпись,0,0,0,sign,{\\fnExcalifont\\b1\\1aFF\\shad0\\bord4\\pos(783,318)}Никайдо
    Dialogue: 1,0:21:32.81,0:21:39.81,Основной,Надпись,0,0,0,sign,{\\fnExcalifont\\b1\\shad0\\bord0\\pos(806.53,399.2)}Нагано
    Dialogue: 0,0:21:32.81,0:21:39.81,Основной,Надпись,0,0,0,sign,{\\fnExcalifont\\1a&HFF&\\bord4\\pos(806.53,399.2)}Нагано
    Dialogue: 0,0:21:40.00,0:21:42.00,Основной,,0,0,0,,{\\alpha&HFF&}Скрыто
    Dialogue: 0,0:21:40.00,0:21:42.00,Основной,,0,0,0,,{\\1a&H80&}Видно наполовину
    """

    // The same moment in the file's WebVTT copy: the outline copies are plain duplicates there.
    private let vtt = """
    WEBVTT

    21:32.810 --> 21:39.810
    <b>Никайдо</b>

    21:32.810 --> 21:39.810
    <b>Никайдо</b>

    21:32.810 --> 21:39.810
    <b>Нагано</b>

    21:32.810 --> 21:39.810
    <b>Нагано</b>
    """

    func testOutlineCopiesAreLeftOut() {
        let cues = SubtitleParser.parse(ass, format: "ass")
        XCTAssertEqual(SubtitleParser.text(at: 21 * 60 + 39, in: cues), "Никайдо\nНагано")
        XCTAssertEqual(SubtitleParser.text(at: 21 * 60 + 41, in: cues), "Видно наполовину")
    }

    func testRepeatedLinesShowOnce() {
        let cues = SubtitleParser.parse(vtt, format: "vtt")
        XCTAssertEqual(cues.count, 4)
        XCTAssertEqual(SubtitleParser.text(at: 21 * 60 + 39, in: cues), "Никайдо\nНагано")
    }
}
