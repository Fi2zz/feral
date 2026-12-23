import Foundation

public protocol KimiAuthHTTP: Sendable {
    func postForm(
        path: String,
        fields: [String: String],
        headers: [String: String],
        allowErrorStatus: Bool
    ) async throws -> Data

    func postFormWithStatus(
        path: String,
        fields: [String: String],
        headers: [String: String],
        allowErrorStatus: Bool
    ) async throws -> (Data, Int)
}

extension KimiAuthHTTP {
    public func postFormWithStatus(
        path: String,
        fields: [String: String],
        headers: [String: String],
        allowErrorStatus: Bool
    ) async throws -> (Data, Int) {
        let data = try await postForm(
            path: path, fields: fields, headers: headers, allowErrorStatus: allowErrorStatus
        )
        return (data, 200)
    }
}

public struct URLSessionKimiAuthHTTP: KimiAuthHTTP {
    public var baseURL: URL
    public var session: URLSession

    public init(
        baseURL: URL = URL(string: KimiRelay.authOrigin)!,
        session: URLSession? = nil
    ) {
        self.baseURL = baseURL
        self.session = session ?? URLSessionKimiHTTPTransport.makeDefaultSession(timeout: 35)
    }

    public func postForm(
        path: String,
        fields: [String: String],
        headers: [String: String],
        allowErrorStatus: Bool
    ) async throws -> Data {
        try await postFormWithStatus(
            path: path, fields: fields, headers: headers, allowErrorStatus: allowErrorStatus
        ).0
    }

    public func postFormWithStatus(
        path: String,
        fields: [String: String],
        headers: [String: String],
        allowErrorStatus: Bool
    ) async throws -> (Data, Int) {
        let url: URL
        if path.lowercased().hasPrefix("http://") || path.lowercased().hasPrefix("https://") {
            guard let full = URL(string: path) else { throw KimiAuthError.invalidResponse }
            url = full
        } else {
            var base = baseURL.absoluteString
            while base.hasSuffix("/") { base.removeLast() }
            let suffix = path.hasPrefix("/") ? path : "/" + path
            guard let full = URL(string: base + suffix) else { throw KimiAuthError.invalidResponse }
            url = full
        }

        var request = URLRequest(url: url, timeoutInterval: 35)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.httpBody = Self.formBody(fields)

        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status >= 400, !allowErrorStatus {
            throw KimiAuthError.http(status)
        }
        return (data, status)
    }

    public static func formBody(_ fields: [String: String]) -> Data {
        let allowed = CharacterSet(
            charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~"
        )
        let encoded = fields.map { key, value -> String in
            let encodedKey = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let encodedValue = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(encodedKey)=\(encodedValue)"
        }
        return Data(encoded.sorted().joined(separator: "&").utf8)
    }
}
