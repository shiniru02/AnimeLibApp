import XCTest
@testable import AnimeLib

/// Whether the widget that draws the island can run as it was signed.
final class WidgetCheckTests: XCTestCase {
    private func problem(_ app: String, _ profile: String?, _ widget: String?, _ widgetProfile: String?) -> String? {
        WidgetCheck.problem(app: app, appProfile: profile, widget: widget, widgetProfile: widgetProfile)
    }

    func testWorking() {
        XCTAssertNil(problem("a.b", nil, "a.b.w", nil), "a simulator has no profiles")
        XCTAssertNil(problem("a.b", "T.a.b", "a.b.w", "T.a.b.w"))
        XCTAssertNil(problem("a.b", "T.*", "a.b.w", "T.*"))
        XCTAssertNil(problem("a.b", "T.a.*", "a.b.w", "T.a.*"))
    }

    func testBroken() {
        XCTAssertNotNil(problem("a.b", "T.a.b", nil, nil), "left out")
        XCTAssertNotNil(problem("a.b", "T.a.b", "a.b.w", "T.a.b"), "a profile for the app alone")
        XCTAssertNotNil(problem("a.b", "T.a.b", "a.b.w", nil), "not signed")
        XCTAssertNotNil(problem("c.d", "T.c.d", "a.b.w", "T.a.b.w"), "the app was renamed, the widget not")
    }

    /// The build itself has its widget.
    func testThisBuild() { XCTAssertNil(WidgetCheck.problem) }
}
