import Foundation

/// 内部容错解码工具：任何非必需/形态漂移字段都不抛错，避免 2.7–2.11 差异导致整页失败。
extension KeyedDecodingContainer {
    func decodeLenientString(forKey key: Key) -> String? {
        if let value = try? decode(String.self, forKey: key) { return value }
        if let value = try? decode(Int64.self, forKey: key) { return String(value) }
        if let value = try? decode(Double.self, forKey: key), value.isFinite {
            return JSONValue.number(value).text
        }
        return nil
    }

    func decodeStrictString(forKey key: Key) -> String? {
        try? decode(String.self, forKey: key)
    }

    func decodeLenientInt(forKey key: Key) -> Int? {
        if let value = try? decode(Int.self, forKey: key) { return value }
        if let value = try? decode(Double.self, forKey: key),
           value.isFinite, value >= Double(Int.min), value < Double(Int.max) {
            return Int(value)
        }
        if let value = try? decode(String.self, forKey: key) {
            return Int(value.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    func decodeLenientInt64(forKey key: Key) -> Int64? {
        if let value = try? decode(Int64.self, forKey: key) { return value }
        if let value = try? decode(Double.self, forKey: key),
           value.isFinite, value >= Double(Int64.min), value < Double(Int64.max) {
            return Int64(value)
        }
        if let value = try? decode(String.self, forKey: key) {
            return Int64(value.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    func decodeLenientDouble(forKey key: Key) -> Double? {
        if let value = try? decode(Double.self, forKey: key), value.isFinite { return value }
        if let value = try? decode(String.self, forKey: key),
           let parsed = Double(value.trimmingCharacters(in: .whitespacesAndNewlines)),
           parsed.isFinite {
            return parsed
        }
        return nil
    }

    func decodeLenientBool(forKey key: Key) -> Bool? {
        if let value = try? decode(Bool.self, forKey: key) { return value }
        if let value = try? decode(String.self, forKey: key) {
            switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true": return true
            case "false": return false
            default: return nil
            }
        }
        return nil
    }

    func decodeLenientDate(forKey key: Key) -> Date? {
        if let text = try? decode(String.self, forKey: key) {
            return KimiDate.parse(text)
        }
        // 数字或非默认 dateDecodingStrategy 时走 Date 自身解码，与 Codable 编码策略对称
        return try? decode(Date.self, forKey: key)
    }

    func decodeLenientJSON(forKey key: Key) -> JSONValue? {
        try? decode(JSONValue.self, forKey: key)
    }

    /// 数组解码：key 缺失/null/非数组返回 nil；数组内单个坏元素跳过而不丢整组。
    func decodeLenientArray<T: Decodable>(_ type: T.Type, forKey key: Key) -> [T]? {
        guard var container = try? nestedUnkeyedContainer(forKey: key) else { return nil }
        var result: [T] = []
        while !container.isAtEnd {
            if let value = try? container.decode(T.self) {
                result.append(value)
            } else if (try? container.decode(JSONValue.self)) == nil {
                // 无法前进一步时兜底退出，绝不死循环
                break
            }
        }
        return result
    }

    func decodeLossyArray<T: Decodable>(_ type: T.Type, forKey key: Key) -> [T] {
        decodeLenientArray(type, forKey: key) ?? []
    }

    /// `[String: Bool]` 逐元素容错：key 缺失/null/非对象返回 nil；单个非 Bool 值跳过该键而不丢整组。
    func decodeLenientBoolDictionary(forKey key: Key) -> [String: Bool]? {
        guard let value = try? decode(JSONValue.self, forKey: key), let object = value.objectValue else {
            return nil
        }
        return object.compactMapValues { $0.boolValue }
    }

    /// `[String]` 逐元素容错：key 缺失/null/非数组返回 nil；单个非 String 元素跳过而不丢整组。
    func decodeLenientStringArray(forKey key: Key) -> [String]? {
        decodeLenientArray(String.self, forKey: key)
    }
}
