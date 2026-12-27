@testable import AnimeLib
import XCTest

/// Kodik's files have a little sound between every two frames: the sound
/// is asked for in many ranges at once (multipart/byteranges), not with the
/// video around it (2.59.4: 51 MB for five minutes, now 5 MB).
final class SoundOnlyRangesTests: XCTestCase {
    private func body(_ parts: [(Int64, String)], mark: String = "00000000000000000426") -> Data {
        var s = ""
        for (at, text) in parts {
            s += "\r\n--\(mark)\r\nContent-Type: video/mp4\r\nContent-Range: bytes \(at)-\(at + Int64(text.utf8.count) - 1)/5000\r\n\r\n\(text)"
        }
        s += "\r\n--\(mark)--\r\n"
        return Data(s.utf8)
    }

    func testManyRangesInOneAnswer() throws {
        let data = body([(100, "abc"), (1000, "--0000 not the mark"), (2000, "\r\n\r\nxyz")])
        let parts = try XCTUnwrap(Mp4Audio.parts(data, type: "multipart/byteranges; boundary=00000000000000000426", range: nil))
        XCTAssertEqual(parts.map(\.0), [100, 1000, 2000])
        XCTAssertEqual(parts.map { String(decoding: $0.1, as: UTF8.self) }, ["abc", "--0000 not the mark", "\r\n\r\nxyz"])
    }

    func testOneRangeComesAsItIs() throws {
        let parts = try XCTUnwrap(Mp4Audio.parts(Data("abcd".utf8), type: "video/mp4", range: "bytes 40-43/5000"))
        XCTAssertEqual(parts.count, 1)
        XCTAssertEqual(parts[0].0, 40)
        XCTAssertEqual(parts[0].1, Array("abcd".utf8))
    }

    func testCutAnswerIsRefused() {
        var data = body([(100, "abcdef")])
        data = data.prefix(data.count - 31)  // into the sound itself
        XCTAssertNil(Mp4Audio.parts(data, type: "multipart/byteranges; boundary=00000000000000000426", range: nil))
    }

    /// A request's ranges stay under the header the server takes and the
    /// bytes one answer gives fast; the sound is all asked for, in order.
    func testRequestsStayUnderTheServersLimits() async throws {
        // Five minutes of a Kodik file: 24 sound pieces a second, frames between.
        var exact: [(Int64, Int64)] = []
        var at: Int64 = 10_000_000
        for _ in 0..<7_242 {
            exact.append((at, at + 470))
            at += 7_700
        }
        let asked = AskedRanges()
        let lines = KodikLines { req, _ in
            let header = req.value(forHTTPHeaderField: "Range") ?? ""
            await asked.add(header)
            let ranges = header.dropFirst("bytes=".count).split(separator: ",").map { r -> (Int64, Int64) in
                let e = r.split(separator: "-")
                return (Int64(e[0])!, Int64(e[1])!)
            }
            var s = Data()
            for (a, z) in ranges {
                s += Data("\r\n--M\r\nContent-Range: bytes \(a)-\(z)/99000000\r\n\r\n".utf8)
                s += Data(repeating: 7, count: Int(z - a + 1))
            }
            s += Data("\r\n--M--\r\n".utf8)
            let http = HTTPURLResponse(url: req.url!, statusCode: 206, httpVersion: nil,
                                       headerFields: ["Content-Type": "multipart/byteranges; boundary=M"])!
            return (s, http)
        }
        let got = try await Mp4Audio.soundOnly(Self.index, exact, headers: [:], turn: {}, lines: lines)
        let result = try XCTUnwrap(got)
        let headers = await asked.all
        XCTAssertEqual(result.requests, headers.count)
        XCTAssertLessThan(headers.count, 80, "not one request per piece")
        XCTAssertTrue(headers.allSatisfy { $0.count <= Mp4Audio.rangesHeader + 20 }, "\(headers.map(\.count).max() ?? 0)")
        XCTAssertEqual(result.parts.sorted { $0.0 < $1.0 }.map(\.0), exact.map(\.0), "every piece of sound, once")
        XCTAssertEqual(result.parts.reduce(0) { $0 + $1.1.count }, 7_242 * 470)
    }

    private static let index = Mp4Audio.Index(
        url: URL(string: "https://kodik.test/a.mp4")!, length: 99_000_000, prefix: [], boxes: [], moovOffset: 0, moov: [],
        moovHeader: 8, timescale: 44_100, duration: 1_400, times: [], sizes: [], offsets: [], fetched: 0
    )
}

private actor AskedRanges {
    var all: [String] = []
    func add(_ s: String) { all.append(s) }
}
