import XCTest
@testable import AnimeLib

/// Settings in a backup: each kept value goes out and comes back the same.
final class BackupCodingTests: XCTestCase {
    private func roundTrip(_ prefs: [String: AnyCodable]) throws -> [String: AnyCodable] {
        try JSONDecoder().decode([String: AnyCodable].self, from: JSONEncoder().encode(prefs))
    }

    private func describe(_ v: AnyCodable?) -> String {
        switch v {
        case .bool(let b)?: return "bool \(b)"
        case .int(let i)?: return "int \(i)"
        case .double(let d)?: return "double \(d)"
        case .string(let s)?: return "string \(s)"
        case nil: return "nil"
        }
    }

    func testWrapsWhatSettingsHold() {
        XCTAssertEqual(describe(AnyCodable(true)), "bool true")
        XCTAssertEqual(describe(AnyCodable(false)), "bool false")
        XCTAssertEqual(describe(AnyCodable(42)), "int 42")
        XCTAssertEqual(describe(AnyCodable(-3)), "int -3")
        XCTAssertEqual(describe(AnyCodable(2.5)), "double 2.5")
        XCTAssertEqual(describe(AnyCodable("Лента")), "string Лента")
        // A whole double is kept as a whole number.
        XCTAssertEqual(describe(AnyCodable(2.0)), "int 2")
        // 1 is a number, not «true».
        XCTAssertEqual(describe(AnyCodable(NSNumber(value: 1))), "int 1")
    }

    func testOtherTypesAreLeftOut() {
        XCTAssertNil(AnyCodable([1, 2]))
        XCTAssertNil(AnyCodable(["a": 1]))
        XCTAssertNil(AnyCodable(Date()))
        XCTAssertNil(AnyCodable(Data([1])))
    }

    func testRoundTrip() throws {
        let prefs: [String: AnyCodable] = [
            "autoNext": .bool(true), "pip": .bool(false), "quality": .int(1080), "big": .int(Int.max),
            "negative": .int(-7), "speed": .double(1.25), "tiny": .double(0.001), "huge": .double(1e300),
            "startTab": .string("feed"), "empty": .string(""), "text": .string("Смотрю «тест» ✓"),
        ]
        let back = try roundTrip(prefs)
        XCTAssertEqual(Set(back.keys), Set(prefs.keys))
        for (k, v) in prefs {
            XCTAssertEqual(describe(back[k]), describe(v), k)
        }
    }

    func testWholeDoubleComesBackAsTheSameNumber() throws {
        let back = try roundTrip(["rate": .double(2.0)])
        let raw = try XCTUnwrap(back["rate"]?.raw as? NSNumber)
        XCTAssertEqual(raw.doubleValue, 2.0)
    }

    func testFromUserDefaults() throws {
        let suite = "BackupCodingTests"
        let d = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { d.removePersistentDomain(forName: suite) }
        d.set(true, forKey: "b"); d.set(5, forKey: "i"); d.set(0.5, forKey: "f"); d.set("s", forKey: "s")
        XCTAssertEqual(describe(d.object(forKey: "b").flatMap { AnyCodable($0) }), "bool true")
        XCTAssertEqual(describe(d.object(forKey: "i").flatMap { AnyCodable($0) }), "int 5")
        XCTAssertEqual(describe(d.object(forKey: "f").flatMap { AnyCodable($0) }), "double 0.5")
        XCTAssertEqual(describe(d.object(forKey: "s").flatMap { AnyCodable($0) }), "string s")
    }

    func testBrokenValueFailsTheDecode() {
        XCTAssertThrowsError(try JSONDecoder().decode([String: AnyCodable].self, from: Data(#"{"a":[1]}"#.utf8)))
        XCTAssertThrowsError(try JSONDecoder().decode([String: AnyCodable].self, from: Data(#"{"a":null}"#.utf8)))
    }
}
