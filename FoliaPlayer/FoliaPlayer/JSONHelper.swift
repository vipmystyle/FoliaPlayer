import Foundation

// 平台接口字段经常变化，用宽容的字典取值代替严格 Codable，避免字段改名就整页失败。

typealias JSONDict = [String: Any]

enum JSONHelper {
    static func parse(_ data: Data) -> JSONDict? {
        (try? JSONSerialization.jsonObject(with: data)) as? JSONDict
    }

    static func dict(_ value: Any?) -> JSONDict? { value as? JSONDict }

    static func array(_ value: Any?) -> [Any] { value as? [Any] ?? [] }

    static func dictArray(_ value: Any?) -> [JSONDict] {
        array(value).compactMap { $0 as? JSONDict }
    }

    static func string(_ value: Any?) -> String? {
        if let text = value as? String { return text.isEmpty ? nil : text }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    static func int(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        if let text = value as? String { return Int(text) }
        return nil
    }

    static func int64(_ value: Any?) -> Int64? {
        if let number = value as? NSNumber { return number.int64Value }
        if let text = value as? String { return Int64(text) }
        return nil
    }

    /// 按多个候选键名依次取值（字段大小写不一时用）。
    static func first(_ dict: JSONDict, _ keys: [String]) -> Any? {
        for key in keys {
            if let value = dict[key], !(value is NSNull) { return value }
        }
        return nil
    }

    static func encode(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    }

    static func formEncode(_ params: [(String, String)]) -> Data {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let body = params.map { key, value in
            let encoded = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(key)=\(encoded)"
        }.joined(separator: "&")
        return Data(body.utf8)
    }

    static func queryURL(_ base: String, _ params: [(String, String)]) -> URL? {
        guard var components = URLComponents(string: base) else { return nil }
        components.queryItems = params.map { URLQueryItem(name: $0.0, value: $0.1) }
        return components.url
    }

    /// 正则取第一个捕获组。
    static func regexCapture(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              match.numberOfRanges > 1,
              let captureRange = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[captureRange])
    }
}
