import SwiftUI
import XCTest
@testable import AnimeLib

/// The skip button's text is short only where the whole one doesn't fit.
@MainActor
final class SkipLabelTests: XCTestCase {
    func testShortWhereItDoesNotFit() {
        for kind in [SkipSegment.Kind.opening, .ending, .recap, .intro] {
            let part = SkipSegment(kind: kind, from: 10, to: 100)
            func width(in w: CGFloat) -> CGFloat {
                UIHostingController(rootView: SkipLabel(part: part)).sizeThatFits(in: CGSize(width: w, height: 34)).width
            }
            let whole = width(in: 400)
            XCTAssertLessThan(width(in: whole - 5), whole - 30, "the short one")
            XCTAssertEqual(width(in: whole + 1), whole, accuracy: 0.5)
            // The narrowest iPhone, 375 pt: margins, the time, full screen, gaps.
            XCTAssertLessThan(width(in: whole - 5), 375 - 24 - 130 - 34 - 16)
        }
    }
}
