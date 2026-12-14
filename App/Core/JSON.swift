import Foundation

/// Loosely typed JSON. The site's API changes field types from time to time,
/// so we read values defensively instead of failing a whole Decodable model.
enum JSON {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSON])
    case object([String: JSON])

    static func parse(_ data: Data) throws -> JSON {
        if data.isEmpty { return .null }
        let any = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        return from(any)
    }

    static func from(_ any: Any) -> JSON {
        switch any {
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return .bool(n.boolValue) }
            return .number(n.doubleValue)
        case let s as String:
            return .string(s)
        case let a as [Any]:
            return .array(a.map { from($0) })
        case let o as [String: Any]:
            return .object(o.mapValues { from($0) })
        default:
            return .null
        }
    }

    subscript(key: String) -> JSON {
        if case .object(let o) = self { return o[key] ?? .null }
        return .null
    }

    var array: [JSON] {
        if case .array(let a) = self { return a }
        return []
    }

    var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    var isObject: Bool {
        if case .object = self { return true }
        return false
    }

    /// Non-empty string; numbers are turned into text.
    var string: String? {
        switch self {
        case .string(let s):
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        case .number(let n):
            guard n.isFinite else { return nil }
            return n == n.rounded() && abs(n) < 1e15 ? String(Int64(n)) : String(n)
        default:
            return nil
        }
    }

    var int: Int? {
        switch self {
        case .number(let n): return Self.safeInt(n)
        case .string(let s): return Int(s) ?? Double(s).flatMap(Self.safeInt)
        case .bool(let b): return b ? 1 : 0
        default: return nil
        }
    }

    private static func safeInt(_ d: Double) -> Int? {
        guard d.isFinite, abs(d) < 9e15 else { return nil }
        return Int(d)
    }

    var double: Double? {
        switch self {
        case .number(let n): return n.isFinite ? n : nil
        case .string(let s): return Double(s).flatMap { $0.isFinite ? $0 : nil }
        default: return nil
        }
    }

    var bool: Bool? {
        switch self {
        case .bool(let b): return b
        case .number(let n): return n != 0
        case .string(let s): return s == "1" || s.lowercased() == "true"
        default: return nil
        }
    }

    /// The API wraps most answers in `{"data": ...}`.
    var data: JSON {
        let d = self["data"]
        return d.isNull ? self : d
    }
}
