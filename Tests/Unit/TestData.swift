import Foundation

/// Files saved next to the unit tests (Tests/Unit/Resources).
enum TestData {
    private final class Marker {}

    static func data(_ name: String, _ ext: String) throws -> Data {
        let bundle = Bundle(for: Marker.self)
        guard let url = bundle.url(forResource: name, withExtension: ext) else {
            throw NSError(domain: "TestData", code: 1, userInfo: [NSLocalizedDescriptionKey: "Нет файла \(name).\(ext)"])
        }
        return try Data(contentsOf: url)
    }

    static func text(_ name: String, _ ext: String) throws -> String {
        String(decoding: try data(name, ext), as: UTF8.self)
    }
}
